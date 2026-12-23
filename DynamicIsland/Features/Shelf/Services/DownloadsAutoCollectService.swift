/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import CoreServices
import Defaults
import Foundation

/// Heap box passed to the FSEventStream callback. The stream retains it through
/// the context retain/release callbacks, and callbacks only act while `isActive`
/// so a block queued right before teardown cannot touch a deallocated service.
private final class DownloadsAutoCollectCallbackBox {
    weak var service: DownloadsAutoCollectService?
    var isActive = false
}

private func shelfDownloadsFSEventCallback(
    _ streamRef: ConstFSEventStreamRef,
    _ clientInfo: UnsafeMutableRawPointer?,
    _ numEvents: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIds: UnsafePointer<FSEventStreamEventId>
) {
    guard let clientInfo else { return }
    let box = Unmanaged<DownloadsAutoCollectCallbackBox>.fromOpaque(clientInfo).takeUnretainedValue()
    guard box.isActive, let service = box.service else { return }
    let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
    let flags = Array(UnsafeBufferPointer(start: eventFlags, count: numEvents))
    service.handleEvents(paths: paths, flags: flags)
}

/// Event-driven collector for new files that finish landing in `~/Downloads`.
///
/// Uses an FSEventStream on a utility queue so idle cost is zero and all
/// directory/stat I/O stays off the main actor. Only files that appear after
/// the watcher starts are considered; files already present at launch (or when
/// the setting is turned on) are recorded as the baseline and left alone.
/// Files are never moved or deleted from Downloads.
final class DownloadsAutoCollectService {
    static let shared = DownloadsAutoCollectService()

    typealias Collector = ([URL]) async -> Void
    typealias DirectoryLister = (URL) throws -> [URL]

    private let queue = DispatchQueue(label: "com.atoll.shelf-downloads-autocollect", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let fileManager = FileManager.default
    private let directoryURL: URL
    private let latency: CFTimeInterval
    private let stableInterval: TimeInterval
    private let collector: Collector
    private let listDirectory: DirectoryLister

    // MARK: State confined to `queue`

    private var stream: FSEventStreamRef?
    private var callbackBox: DownloadsAutoCollectCallbackBox?
    private var running = false
    private var baselinePaths: Set<String> = []
    private var pending: [String: PendingFile] = [:]
    private var lastCollectedSignatures: [String: FileSignature] = [:]
    private var verifyWorkItem: DispatchWorkItem?
    private var collectionTask: Task<Void, Never>?
    private var activeCollectionTasks: [UUID: Task<Void, Never>] = [:]
    private var loggedReconcileFailure = false

    private struct PendingFile {
        let url: URL
        var state: ShelfAutoCollectLogic.StabilityState
    }

    private struct FileSignature: Equatable {
        let size: Int64
        let modifiedAt: Date?
    }

    private static let rootChangedFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)

    private static let rescanEventMask: FSEventStreamEventFlags =
        FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
        | FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped)
        | FSEventStreamEventFlags(kFSEventStreamEventFlagKernelDropped)
        | FSEventStreamEventFlags(kFSEventStreamEventFlagEventIdsWrapped)

    init(
        directoryURL: URL? = nil,
        latency: CFTimeInterval = 0.3,
        stableInterval: TimeInterval = 1.5,
        directoryLister: DirectoryLister? = nil,
        collector: Collector? = nil
    ) {
        if let directoryURL {
            self.directoryURL = directoryURL.standardizedFileURL
        } else {
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            self.directoryURL = (downloads ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true))
                .standardizedFileURL
        }
        self.latency = latency
        self.stableInterval = stableInterval
        self.collector = collector ?? Self.defaultCollector
        self.listDirectory = directoryLister ?? { url in
            try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
        }
        queue.setSpecific(key: queueKey, value: 1)
    }

    deinit {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopOnQueue()
        } else {
            queue.sync {
                stopOnQueue()
            }
        }
    }

    /// True once the FSEventStream is live. Useful for tests waiting on the
    /// async start path.
    var isWatching: Bool {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return running
        }
        return queue.sync { running }
    }

    func syncFromDefaults() {
        if Defaults[.autoCollectDownloadsToShelf] {
            start()
        } else {
            stop()
        }
    }

    /// Starts watching without blocking the caller; the baseline snapshot and
    /// stream setup run on the utility queue.
    func start() {
        queue.async { [weak self] in
            self?.startOnQueue()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    /// Used during app termination, where the process is about to exit and the
    /// stream must be torn down before the callback's context dies.
    func stopSynchronously() {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            stopOnQueue()
        } else {
            queue.sync {
                stopOnQueue()
            }
        }
    }

    // MARK: - Queue work

    private func startOnQueue() {
        guard !running else { return }
        guard fileManager.fileExists(atPath: directoryURL.path) else {
            NSLog("⚠️ Downloads directory not found, auto-collect disabled: \(directoryURL.path)")
            return
        }

        let urls: [URL]
        do {
            urls = try listDirectory(directoryURL)
        } catch {
            NSLog("❌ Failed to list Downloads directory, auto-collect disabled: \(error.localizedDescription)")
            return
        }
        baselinePaths = Set(urls.map { $0.standardizedFileURL.path })
        pending.removeAll()
        lastCollectedSignatures.removeAll()
        loggedReconcileFailure = false

        guard startStreamOnQueue() else {
            baselinePaths.removeAll()
            return
        }

        // Reconcile the pre-start snapshot with the directory now that the
        // stream is live: a file created between the snapshot and stream start
        // was in neither the baseline nor the event stream, and would otherwise
        // be missed. Files in the original snapshot stay in the baseline.
        reconcileDirectory()
        scheduleVerification()
    }

    @discardableResult
    private func startStreamOnQueue() -> Bool {
        let box = DownloadsAutoCollectCallbackBox()
        box.service = self
        box.isActive = true

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                Unmanaged<DownloadsAutoCollectCallbackBox>.fromOpaque(info).retain()
                return UnsafeRawPointer(info)
            },
            release: { info in
                guard let info else { return }
                Unmanaged<DownloadsAutoCollectCallbackBox>.fromOpaque(info).release()
            },
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            shelfDownloadsFSEventCallback,
            &context,
            [directoryURL.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) else {
            box.isActive = false
            box.service = nil
            NSLog("❌ Failed to create FSEventStream for Downloads auto-collect")
            return false
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            box.isActive = false
            box.service = nil
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            NSLog("❌ Failed to start FSEventStream for Downloads auto-collect")
            return false
        }

        self.stream = stream
        self.callbackBox = box
        running = true
        return true
    }

    private func stopOnQueue() {
        verifyWorkItem?.cancel()
        verifyWorkItem = nil
        cancelCollectionChain()
        stopStreamOnQueue()
        baselinePaths.removeAll()
        pending.removeAll()
        lastCollectedSignatures.removeAll()
        loggedReconcileFailure = false
    }

    private func stopStreamOnQueue() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        running = false
        if let box = callbackBox {
            box.isActive = false
            box.service = nil
            callbackBox = nil
            // Keep the box alive until any callback block the stream already
            // queued on this serial queue has had a chance to run.
            queue.async { _ = box }
        }
    }

    private func cancelCollectionChain() {
        collectionTask?.cancel()
        collectionTask = nil
        let tasks = Array(activeCollectionTasks.values)
        activeCollectionTasks.removeAll()
        for task in tasks {
            task.cancel()
        }
    }

    func handleEvents(paths: [String], flags: [FSEventStreamEventFlags]) {
        guard running else { return }
        if flags.contains(where: { $0 & Self.rootChangedFlag != 0 }) {
            restartStreamAfterRootChanged()
            return
        }
        var needsRescan = false
        for (index, path) in paths.enumerated() {
            let eventFlags = index < flags.count ? flags[index] : 0
            if eventFlags & Self.rescanEventMask != 0 {
                needsRescan = true
            }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let standardizedPath = url.path

            if eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved) != 0 {
                baselinePaths.remove(standardizedPath)
                pending.removeValue(forKey: standardizedPath)
                lastCollectedSignatures.removeValue(forKey: standardizedPath)
                continue
            }
            if eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 {
                continue
            }
            guard ShelfAutoCollectLogic.isDirectChild(url, of: directoryURL) else { continue }

            if baselinePaths.contains(standardizedPath) {
                // A pre-existing file that was deleted (possibly then recreated)
                // is no longer part of the baseline, so a fresh download with
                // the same name can still be collected later.
                if !fileManager.fileExists(atPath: standardizedPath) {
                    baselinePaths.remove(standardizedPath)
                }
                continue
            }

            evaluateCandidate(url: url)
        }
        if needsRescan {
            reconcileDirectory()
        }
        scheduleVerification()
    }

    /// Bounded, single-level rescan of the watched directory. Used after the
    /// stream starts and on MustScanSubDirs/RootChanged/overflow events.
    func reconcileDirectory() {
        guard running else { return }
        let urls: [URL]
        do {
            urls = try listDirectory(directoryURL)
        } catch {
            if !loggedReconcileFailure {
                loggedReconcileFailure = true
                NSLog("⚠️ Failed to rescan Downloads directory, keeping baseline: \(error.localizedDescription)")
            }
            return
        }
        loggedReconcileFailure = false
        let currentPaths = Set(urls.map { $0.standardizedFileURL.path })
        baselinePaths.formIntersection(currentPaths)
        pruneCollectedSignatures(keeping: currentPaths)

        for url in urls {
            let path = url.standardizedFileURL.path
            guard !baselinePaths.contains(path) else { continue }
            guard ShelfAutoCollectLogic.isDirectChild(url, of: directoryURL) else { continue }
            evaluateCandidate(url: url)
        }
    }

    /// Rebuilds the stream after FSEvents reports the watched root changed
    /// (replaced, renamed or remounted). The replacement directory's current
    /// contents become the new baseline so pre-existing files stay untouched.
    private func restartStreamAfterRootChanged() {
        guard running else { return }
        stopStreamOnQueue()
        pending.removeAll()
        lastCollectedSignatures.removeAll()
        baselinePaths.removeAll()
        loggedReconcileFailure = false

        guard fileManager.fileExists(atPath: directoryURL.path) else {
            NSLog("⚠️ Watched Downloads directory no longer exists: \(directoryURL.path)")
            return
        }
        let urls: [URL]
        do {
            urls = try listDirectory(directoryURL)
        } catch {
            NSLog("❌ Failed to list Downloads directory after root change: \(error.localizedDescription)")
            return
        }
        baselinePaths = Set(urls.map { $0.standardizedFileURL.path })
        guard startStreamOnQueue() else {
            baselinePaths.removeAll()
            return
        }
        reconcileDirectory()
        scheduleVerification()
    }

    /// Runs the event handler on the service queue for deterministic tests.
    func simulateEventsForTesting(paths: [String], flags: [FSEventStreamEventFlags]) {
        queue.sync {
            handleEvents(paths: paths, flags: flags)
        }
    }

    private func pruneCollectedSignatures(keeping existingPaths: Set<String>) {
        lastCollectedSignatures = lastCollectedSignatures.filter { existingPaths.contains($0.key) }
    }

    private func pruneCollectedSignatures() {
        for path in lastCollectedSignatures.keys where !fileManager.fileExists(atPath: path) {
            lastCollectedSignatures.removeValue(forKey: path)
        }
    }

    private func evaluateCandidate(url: URL) {
        let path = url.standardizedFileURL.path
        guard let attributes = eligibleAttributes(for: url) else {
            pending.removeValue(forKey: path)
            if !fileManager.fileExists(atPath: path) {
                lastCollectedSignatures.removeValue(forKey: path)
            }
            return
        }

        let signature = FileSignature(size: attributes.size, modifiedAt: attributes.modifiedAt)
        if pending[path] == nil, lastCollectedSignatures[path] == signature {
            return
        }

        let outcome = ShelfAutoCollectLogic.evaluateStability(
            previous: pending[path]?.state,
            currentSize: attributes.size,
            currentModifiedAt: attributes.modifiedAt,
            now: Date(),
            requiredStableInterval: stableInterval
        )
        guard outcome.isStable else {
            pending[path] = PendingFile(url: url, state: outcome.state)
            return
        }

        pending.removeValue(forKey: path)
        guard lastCollectedSignatures[path] != signature else { return }
        lastCollectedSignatures[path] = signature
        deliver(url)
    }

    private func verifyPending() {
        verifyWorkItem = nil
        pruneCollectedSignatures()
        let urls = pending.values.map(\.url)
        for url in urls {
            evaluateCandidate(url: url)
        }
        scheduleVerification()
    }

    /// Schedules a single one-shot verification at the earliest pending
    /// deadline. No work is scheduled when nothing is waiting to settle.
    private func scheduleVerification() {
        verifyWorkItem?.cancel()
        verifyWorkItem = nil
        guard running, let nextDeadline = pending.values
            .map({ $0.state.observedAt.addingTimeInterval(stableInterval) })
            .min()
        else { return }

        let delay = max(0.05, nextDeadline.timeIntervalSinceNow)
        let work = DispatchWorkItem { [weak self] in
            self?.verifyPending()
        }
        verifyWorkItem = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func eligibleAttributes(for url: URL) -> (size: Int64, modifiedAt: Date?)? {
        guard let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey,
            .isHiddenKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]) else { return nil }
        guard values.isSymbolicLink != true else { return nil }

        let metadata = ShelfAutoCollectLogic.FileMetadata(
            name: url.lastPathComponent,
            isRegularFile: values.isRegularFile == true,
            isHidden: values.isHidden == true
        )
        guard ShelfAutoCollectLogic.isEligible(metadata) else { return nil }
        return (Int64(values.fileSize ?? 0), values.contentModificationDate)
    }

    /// Delivers files one after another on a chained task, so simultaneous
    /// downloads are added to the shelf in discovery order.
    private func deliver(_ url: URL) {
        let collector = self.collector
        let queue = self.queue
        let previous = collectionTask
        let id = UUID()
        let task = Task.detached(priority: .utility) { [weak self] in
            if let previous {
                await previous.value
            }
            defer {
                queue.async { [weak self] in
                    self?.activeCollectionTasks.removeValue(forKey: id)
                }
            }
            guard !Task.isCancelled else { return }
            await collector([url])
        }
        collectionTask = task
        activeCollectionTasks[id] = task
    }

    private static func defaultCollector(_ urls: [URL]) async {
        let items = await Task.detached(priority: .utility) {
            await ShelfDropService.items(from: urls)
        }.value
        guard !items.isEmpty else { return }
        await MainActor.run {
            ShelfStateViewModel.shared.addAutoCollected(items)
        }
    }
}
