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

private func shelfDownloadsFSEventCallback(
    _ streamRef: ConstFSEventStreamRef,
    _ clientInfo: UnsafeMutableRawPointer?,
    _ numEvents: Int,
    _ eventPaths: UnsafeMutableRawPointer,
    _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    _ eventIds: UnsafePointer<FSEventStreamEventId>
) {
    guard let clientInfo else { return }
    let service = Unmanaged<DownloadsAutoCollectService>.fromOpaque(clientInfo).takeUnretainedValue()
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

    private let queue = DispatchQueue(label: "com.atoll.shelf-downloads-autocollect", qos: .utility)
    private let fileManager = FileManager.default
    private let directoryURL: URL
    private let latency: CFTimeInterval
    private let stableInterval: TimeInterval
    private let collector: Collector

    // MARK: State confined to `queue`

    private var stream: FSEventStreamRef?
    private var running = false
    private var baselinePaths: Set<String> = []
    private var pending: [String: PendingFile] = [:]
    private var lastCollectedSignatures: [String: FileSignature] = [:]
    private var verifyWorkItem: DispatchWorkItem?

    private struct PendingFile {
        let url: URL
        var state: ShelfAutoCollectLogic.StabilityState
    }

    private struct FileSignature: Equatable {
        let size: Int64
        let modifiedAt: Date?
    }

    init(
        directoryURL: URL? = nil,
        latency: CFTimeInterval = 0.3,
        stableInterval: TimeInterval = 1.5,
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
    }

    deinit {
        stopSynchronously()
    }

    /// True once the FSEventStream is live. Useful for tests waiting on the
    /// async start path.
    var isWatching: Bool {
        queue.sync { running }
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
    /// stream must be torn down before the callback's `unretained` pointer dies.
    func stopSynchronously() {
        queue.sync {
            stopOnQueue()
        }
    }

    // MARK: - Queue work

    private func startOnQueue() {
        guard !running else { return }
        guard fileManager.fileExists(atPath: directoryURL.path) else {
            NSLog("⚠️ Downloads directory not found, auto-collect disabled: \(directoryURL.path)")
            return
        }

        baselinePaths = Set(
            ((try? fileManager.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil, options: [])) ?? [])
                .map { $0.standardizedFileURL.path }
        )
        pending.removeAll()
        lastCollectedSignatures.removeAll()

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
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
            NSLog("❌ Failed to create FSEventStream for Downloads auto-collect")
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            NSLog("❌ Failed to start FSEventStream for Downloads auto-collect")
            return
        }

        self.stream = stream
        running = true
    }

    private func stopOnQueue() {
        verifyWorkItem?.cancel()
        verifyWorkItem = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        running = false
        baselinePaths.removeAll()
        pending.removeAll()
        lastCollectedSignatures.removeAll()
    }

    fileprivate func handleEvents(paths: [String], flags: [FSEventStreamEventFlags]) {
        guard running else { return }
        for (index, path) in paths.enumerated() {
            let eventFlags = index < flags.count ? flags[index] : 0
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let standardizedPath = url.path

            if eventFlags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved) != 0 {
                baselinePaths.remove(standardizedPath)
                pending.removeValue(forKey: standardizedPath)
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
        scheduleVerification()
    }

    private func evaluateCandidate(url: URL) {
        let path = url.standardizedFileURL.path
        guard let attributes = eligibleAttributes(for: url) else {
            pending.removeValue(forKey: path)
            return
        }

        let outcome = ShelfAutoCollectLogic.evaluateStability(
            previous: pending[path]?.state,
            currentSize: attributes.size,
            now: Date(),
            requiredStableInterval: stableInterval
        )
        guard outcome.isStable else {
            pending[path] = PendingFile(url: url, state: outcome.state)
            return
        }

        pending.removeValue(forKey: path)
        let signature = FileSignature(size: attributes.size, modifiedAt: attributes.modifiedAt)
        guard lastCollectedSignatures[path] != signature else { return }
        lastCollectedSignatures[path] = signature
        deliver(url)
    }

    private func verifyPending() {
        verifyWorkItem = nil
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

    private func deliver(_ url: URL) {
        let collector = self.collector
        Task.detached(priority: .utility) {
            await collector([url])
        }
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
