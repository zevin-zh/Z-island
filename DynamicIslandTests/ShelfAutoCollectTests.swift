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

import XCTest
@testable import Z_island

private actor CollectorRecorder {
    struct Delivery: Sendable {
        let urls: [URL]
        let sizes: [String: Int64]
    }

    private(set) var deliveries: [Delivery] = []

    func record(_ newURLs: [URL]) {
        let sizes = Dictionary(uniqueKeysWithValues: newURLs.compactMap { url -> (String, Int64)? in
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
            return (url.lastPathComponent, Int64(size))
        })
        deliveries.append(Delivery(urls: newURLs, sizes: sizes))
    }

    func snapshot() -> [URL] {
        deliveries.flatMap(\.urls)
    }

    func deliveryCount() -> Int {
        deliveries.count
    }

    func lastDeliverySizes() -> [String: Int64] {
        deliveries.last?.sizes ?? [:]
    }
}

/// Collector that records delivery order and can hold the first delivery open.
private actor OrderedDeliveryProbe {
    private(set) var log: [String] = []
    private var startedFirstWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstHasStarted = false
    private var releaseFirst: CheckedContinuation<Void, Never>?
    private var firstReleased = false

    func collect(_ urls: [URL]) async {
        let name = urls.first?.lastPathComponent ?? ""
        log.append("start:\(name)")
        if name == "first.pdf" {
            firstHasStarted = true
            let waiters = startedFirstWaiters
            startedFirstWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
            if !firstReleased {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if firstReleased {
                        continuation.resume()
                    } else {
                        releaseFirst = continuation
                    }
                }
            }
        }
        log.append("end:\(name)")
    }

    func waitUntilFirstStarts() async {
        if firstHasStarted { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if firstHasStarted {
                continuation.resume()
            } else {
                startedFirstWaiters.append(continuation)
            }
        }
    }

    func releaseFirstDelivery() {
        firstReleased = true
        releaseFirst?.resume()
        releaseFirst = nil
    }

    func snapshot() -> [String] { log }
}

/// 暂存架从「下载」目录自动收集新文件的规则测试。
///
/// 纯逻辑直接测；监听器测试一律使用临时目录与注入的 collector，
/// 不碰用户真实的 ~/Downloads，也不写真实暂存架。
@MainActor
final class ShelfAutoCollectTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AtollAutoCollectTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory, FileManager.default.fileExists(atPath: temporaryDirectory.path) {
            try FileManager.default.removeItem(at: temporaryDirectory)
        }
        temporaryDirectory = nil
        try super.tearDownWithError()
    }

    // MARK: - Pure eligibility

    func testEligibilityRejectsHiddenTemporaryAndNonRegularFiles() {
        func meta(_ name: String, regular: Bool = true, hidden: Bool = false) -> ShelfAutoCollectLogic.FileMetadata {
            ShelfAutoCollectLogic.FileMetadata(name: name, isRegularFile: regular, isHidden: hidden)
        }

        XCTAssertTrue(ShelfAutoCollectLogic.isEligible(meta("report.pdf")))
        XCTAssertTrue(ShelfAutoCollectLogic.isEligible(meta("archive.tar.gz")))
        XCTAssertTrue(ShelfAutoCollectLogic.isEligible(meta("README")))

        XCTAssertFalse(ShelfAutoCollectLogic.isEligible(meta(".DS_Store")))
        XCTAssertFalse(ShelfAutoCollectLogic.isEligible(meta(".hidden.pdf")))
        XCTAssertFalse(ShelfAutoCollectLogic.isEligible(meta("visible.pdf", hidden: true)))
        XCTAssertFalse(ShelfAutoCollectLogic.isEligible(meta("folder", regular: false)))

        for name in ["movie.download", "file.CRDOWNLOAD", "partial.part", "scratch.tmp", "UPPER.PART"] {
            XCTAssertFalse(ShelfAutoCollectLogic.isEligible(meta(name)), "\(name) should be ignored")
        }
    }

    func testDirectChildRejectsNestedFolders() {
        let root = URL(fileURLWithPath: "/tmp/Downloads", isDirectory: true)
        XCTAssertTrue(ShelfAutoCollectLogic.isDirectChild(
            URL(fileURLWithPath: "/tmp/Downloads/file.pdf"), of: root
        ))
        XCTAssertFalse(ShelfAutoCollectLogic.isDirectChild(
            URL(fileURLWithPath: "/tmp/Downloads/sub/file.pdf"), of: root
        ))
        XCTAssertFalse(ShelfAutoCollectLogic.isDirectChild(
            URL(fileURLWithPath: "/tmp/Other/file.pdf"), of: root
        ))
    }

    // MARK: - Pure stability

    func testStabilityRequiresQuietIntervalAndResetsWhenSizeChanges() {
        let start = Date(timeIntervalSince1970: 1_000)
        let modifiedAt = start.addingTimeInterval(-10)
        let interval: TimeInterval = 1.5

        let first = ShelfAutoCollectLogic.evaluateStability(
            previous: nil, currentSize: 100, currentModifiedAt: modifiedAt, now: start,
            requiredStableInterval: interval
        )
        XCTAssertFalse(first.isStable)
        XCTAssertEqual(first.state, .init(size: 100, modifiedAt: modifiedAt, observedAt: start))

        let early = ShelfAutoCollectLogic.evaluateStability(
            previous: first.state, currentSize: 100, currentModifiedAt: modifiedAt,
            now: start.addingTimeInterval(0.5), requiredStableInterval: interval
        )
        XCTAssertFalse(early.isStable)

        let stable = ShelfAutoCollectLogic.evaluateStability(
            previous: early.state, currentSize: 100, currentModifiedAt: modifiedAt,
            now: start.addingTimeInterval(interval), requiredStableInterval: interval
        )
        XCTAssertTrue(stable.isStable)

        let growing = ShelfAutoCollectLogic.evaluateStability(
            previous: stable.state, currentSize: 120, currentModifiedAt: modifiedAt,
            now: start.addingTimeInterval(interval + 0.1), requiredStableInterval: interval
        )
        XCTAssertFalse(growing.isStable)
        XCTAssertEqual(growing.state.size, 120)
        XCTAssertEqual(growing.state.observedAt, start.addingTimeInterval(interval + 0.1))

        let stableAgain = ShelfAutoCollectLogic.evaluateStability(
            previous: growing.state, currentSize: 120, currentModifiedAt: modifiedAt,
            now: start.addingTimeInterval(interval * 2 + 0.1), requiredStableInterval: interval
        )
        XCTAssertTrue(stableAgain.isStable)
    }

    func testStabilityResetsWhenModifiedTimeChangesWithSameSize() {
        let start = Date(timeIntervalSince1970: 2_000)
        let firstModifiedAt = start.addingTimeInterval(-10)
        let rewrittenAt = start.addingTimeInterval(0.8)
        let interval: TimeInterval = 1.5

        let first = ShelfAutoCollectLogic.evaluateStability(
            previous: nil, currentSize: 100, currentModifiedAt: firstModifiedAt, now: start,
            requiredStableInterval: interval
        )
        XCTAssertFalse(first.isStable)

        // Same size but a newer modification date: the quiet window must reset.
        let rewritten = ShelfAutoCollectLogic.evaluateStability(
            previous: first.state, currentSize: 100, currentModifiedAt: rewrittenAt,
            now: start.addingTimeInterval(interval), requiredStableInterval: interval
        )
        XCTAssertFalse(rewritten.isStable)
        XCTAssertEqual(rewritten.state.size, 100)
        XCTAssertEqual(rewritten.state.modifiedAt, rewrittenAt)
        XCTAssertEqual(rewritten.state.observedAt, start.addingTimeInterval(interval))

        let stable = ShelfAutoCollectLogic.evaluateStability(
            previous: rewritten.state, currentSize: 100, currentModifiedAt: rewrittenAt,
            now: start.addingTimeInterval(interval + 1.5), requiredStableInterval: interval
        )
        XCTAssertTrue(stable.isStable)
    }

    // MARK: - Dedup and limit integration

    func testMergeSkipsSamePathAndContentDuplicates() {
        let existingFile = ShelfItem(
            kind: .file(bookmark: Data([1])),
            isTemporary: false,
            cachedDisplayName: "a.pdf",
            cachedPath: "/tmp/Downloads/a.pdf"
        )
        let duplicatePath = ShelfItem(
            kind: .file(bookmark: Data([2])),
            isTemporary: false,
            cachedDisplayName: "a.pdf",
            cachedPath: "/tmp/Downloads/a.pdf"
        )
        let freshFile = ShelfItem(
            kind: .file(bookmark: Data([3])),
            isTemporary: false,
            cachedDisplayName: "b.pdf",
            cachedPath: "/tmp/Downloads/b.pdf"
        )
        let existingText = ShelfItem(kind: .text(string: "same text"))
        let duplicateText = ShelfItem(kind: .text(string: "same text"))

        let result = ShelfAutoCollectLogic.merge(
            existing: [existingFile, existingText],
            incoming: [duplicatePath, freshFile, freshFile, duplicateText]
        )

        XCTAssertEqual(result.added.map(\.identityKey), [freshFile.identityKey])
        XCTAssertEqual(result.kept.map(\.identityKey), [existingFile.identityKey, existingText.identityKey, freshFile.identityKey])
        XCTAssertTrue(result.evicted.isEmpty)
    }

    func testMergeAtLimitEvictsOldestItems() {
        let existing = (0..<ShelfStateViewModel.maxItemCount).map { index in
            ShelfItem(kind: .text(string: "item-\(index)"))
        }
        let incoming = (0..<3).map { index in
            ShelfItem(kind: .text(string: "new-\(index)"))
        }

        let result = ShelfAutoCollectLogic.merge(existing: existing, incoming: incoming)

        XCTAssertEqual(result.added.map(\.displayName), ["new-0", "new-1", "new-2"])
        XCTAssertEqual(result.kept.count, ShelfStateViewModel.maxItemCount)
        XCTAssertEqual(result.evicted.map(\.displayName), ["item-0", "item-1", "item-2"])
        XCTAssertEqual(result.kept.first?.displayName, "item-3")
        XCTAssertEqual(result.kept.last?.displayName, "new-2")
    }

    func testMergeDuplicateOnlyLeavesShelfUntouched() {
        let existing = [ShelfItem(kind: .text(string: "only"))]
        let duplicate = ShelfItem(kind: .text(string: "only"))

        let result = ShelfAutoCollectLogic.merge(existing: existing, incoming: [duplicate])

        XCTAssertTrue(result.added.isEmpty)
        XCTAssertEqual(result.kept.map(\.id), existing.map(\.id))
        XCTAssertTrue(result.evicted.isEmpty)
    }

    func testDropServiceCreatesBookmarkWithCachedPathAndPersistedSemantics() async throws {
        let fileURL = temporaryDirectory.appendingPathComponent("sample.pdf")
        try Data("hello".utf8).write(to: fileURL)

        let items = await ShelfDropService.items(from: [fileURL])

        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.cachedPath, fileURL.standardizedFileURL.path)
        XCTAssertEqual(items.first?.isTemporary, false)
    }

    // MARK: - Watcher integration (temporary directory only)

    private func waitForWatcher(_ service: DownloadsAutoCollectService, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if service.isWatching { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待监听器启动超时")
    }

    private func waitForCollected(
        _ recorder: CollectorRecorder,
        count: Int,
        timeout: TimeInterval = 5
    ) async throws -> [URL] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let urls = await recorder.snapshot()
            if urls.count >= count { return urls }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待收集文件超时")
        return await recorder.snapshot()
    }

    /// Polls for a generous window and fails immediately if anything is
    /// collected, so a buggy collector that eventually delivers cannot pass.
    private func assertNoCollection(
        _ recorder: CollectorRecorder,
        duration: TimeInterval = 1.0,
        message: String
    ) async throws {
        let deadline = Date().addingTimeInterval(duration)
        while Date() < deadline {
            let collected = await recorder.snapshot()
            if !collected.isEmpty {
                XCTFail("\(message): \(collected)")
                return
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func makeService(
        recorder: CollectorRecorder,
        latency: CFTimeInterval = 0.05,
        stableInterval: TimeInterval = 0.15,
        directoryLister: DownloadsAutoCollectService.DirectoryLister? = nil
    ) -> DownloadsAutoCollectService {
        DownloadsAutoCollectService(
            directoryURL: temporaryDirectory,
            latency: latency,
            stableInterval: stableInterval,
            directoryLister: directoryLister
        ) { urls in
            await recorder.record(urls)
        }
    }

    private func waitForProbeLog(
        _ probe: OrderedDeliveryProbe,
        timeout: TimeInterval = 5,
        until predicate: ([String]) -> Bool
    ) async -> [String] {
        let deadline = Date().addingTimeInterval(timeout)
        var log = await probe.snapshot()
        while Date() < deadline {
            if predicate(log) { return log }
            try? await Task.sleep(nanoseconds: 20_000_000)
            log = await probe.snapshot()
        }
        return log
    }

    func testWatcherCollectsNewFileAfterSizeStabilizes() async throws {
        let recorder = CollectorRecorder()
        let service = makeService(recorder: recorder, latency: 0.05, stableInterval: 0.3)
        defer { service.stopSynchronously() }

        service.start()
        try await waitForWatcher(service)

        let fileURL = temporaryDirectory.appendingPathComponent("report.pdf")
        let firstPart = Data("first part".utf8)
        let secondPart = Data(" second part".utf8)
        try firstPart.write(to: fileURL)

        // Well before the 0.3s quiet deadline nothing may be delivered.
        try await Task.sleep(nanoseconds: 150_000_000)
        let early = await recorder.snapshot()
        XCTAssertTrue(early.isEmpty, "稳定期内不应提前收集: \(early)")

        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: secondPart)
        try handle.close()

        let collected = try await waitForCollected(recorder, count: 1)
        XCTAssertEqual(collected.map(\.lastPathComponent), ["report.pdf"])
        let sizes = await recorder.lastDeliverySizes()
        XCTAssertEqual(sizes["report.pdf"], Int64(firstPart.count + secondPart.count))
        let deliveryCount = await recorder.deliveryCount()
        XCTAssertEqual(deliveryCount, 1)
    }

    func testWatcherIgnoresTemporaryAndHiddenNames() async throws {
        let recorder = CollectorRecorder()
        let service = makeService(recorder: recorder)
        defer { service.stopSynchronously() }

        service.start()
        try await waitForWatcher(service)

        let names = ["movie.download", "big.CRDOWNLOAD", "partial.part", "scratch.tmp", ".hidden.pdf"]
        for (index, name) in names.enumerated() {
            try Data("payload-\(index)".utf8).write(to: temporaryDirectory.appendingPathComponent(name))
        }
        try await assertNoCollection(recorder, message: "临时/隐藏文件不应被收集")
    }

    func testWatcherIgnoresFilesAlreadyPresentAtStart() async throws {
        let existingURL = temporaryDirectory.appendingPathComponent("old.txt")
        try Data("old".utf8).write(to: existingURL)

        let recorder = CollectorRecorder()
        let service = makeService(recorder: recorder)
        defer { service.stopSynchronously() }

        service.start()
        try await waitForWatcher(service)

        let handle = try FileHandle(forWritingTo: existingURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("-modified".utf8))
        try handle.close()

        try await assertNoCollection(recorder, message: "启用前已存在的文件不应被自动收集")
    }

    func testWatcherCollectsRenamedCompletedDownload() async throws {
        let recorder = CollectorRecorder()
        let service = makeService(recorder: recorder)
        defer { service.stopSynchronously() }

        service.start()
        try await waitForWatcher(service)

        let tempURL = temporaryDirectory.appendingPathComponent("archive.zip.download")
        let finalURL = temporaryDirectory.appendingPathComponent("archive.zip")
        let payload = Data("zip-bytes".utf8)
        try payload.write(to: tempURL)
        try FileManager.default.moveItem(at: tempURL, to: finalURL)

        let collected = try await waitForCollected(recorder, count: 1)
        XCTAssertEqual(collected.map(\.lastPathComponent), ["archive.zip"])
        let sizes = await recorder.lastDeliverySizes()
        XCTAssertEqual(sizes["archive.zip"], Int64(payload.count))
        let deliveryCount = await recorder.deliveryCount()
        XCTAssertEqual(deliveryCount, 1)
    }

    func testWatcherStopPreventsFurtherCollection() async throws {
        let recorder = CollectorRecorder()
        let service = makeService(recorder: recorder)

        service.start()
        try await waitForWatcher(service)
        service.stopSynchronously()
        XCTAssertFalse(service.isWatching)

        let fileURL = temporaryDirectory.appendingPathComponent("after-stop.pdf")
        try Data("should not arrive".utf8).write(to: fileURL)
        try await assertNoCollection(recorder, message: "停止后不应继续收集")
    }

    func testWatcherCollectsFileCreatedBetweenSnapshotAndStreamStart() async throws {
        let recorder = CollectorRecorder()
        let existingURL = temporaryDirectory.appendingPathComponent("old.txt")
        try Data("old".utf8).write(to: existingURL)
        let raceURL = temporaryDirectory.appendingPathComponent("race.pdf")
        let lock = NSLock()
        var didInject = false
        let lister: DownloadsAutoCollectService.DirectoryLister = { url in
            let urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
            lock.lock()
            let shouldInject = !didInject
            didInject = true
            lock.unlock()
            if shouldInject {
                try Data("race".utf8).write(to: raceURL)
            }
            return urls
        }
        let service = makeService(
            recorder: recorder,
            latency: 0.05,
            stableInterval: 0.15,
            directoryLister: lister
        )
        defer { service.stopSynchronously() }

        service.start()
        let collected = try await waitForCollected(recorder, count: 1)
        XCTAssertEqual(collected.map(\.lastPathComponent), ["race.pdf"])
        try await Task.sleep(nanoseconds: 400_000_000)
        let all = await recorder.snapshot()
        XCTAssertEqual(all.map(\.lastPathComponent), ["race.pdf"], "既有文件必须留在基线里")
    }

    func testFailedRescanKeepsBaselineWithoutCollectingExistingFiles() async throws {
        let recorder = CollectorRecorder()
        let existingURL = temporaryDirectory.appendingPathComponent("old.txt")
        try Data("old".utf8).write(to: existingURL)
        let lock = NSLock()
        var shouldFail = false
        let lister: DownloadsAutoCollectService.DirectoryLister = { url in
            lock.lock()
            let fail = shouldFail
            lock.unlock()
            if fail { throw CocoaError(.fileReadUnknown) }
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
        }
        let service = makeService(recorder: recorder, directoryLister: lister)
        defer { service.stopSynchronously() }

        service.start()
        try await waitForWatcher(service)

        lock.lock(); shouldFail = true; lock.unlock()
        service.simulateEventsForTesting(
            paths: [temporaryDirectory.path],
            flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)]
        )
        lock.lock(); shouldFail = false; lock.unlock()
        service.simulateEventsForTesting(
            paths: [temporaryDirectory.path],
            flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)]
        )

        try await assertNoCollection(
            recorder,
            duration: 0.6,
            message: "读取失败不应清空基线，既有文件不应被收集"
        )
    }

    func testRootChangedRebuildsStreamAndTreatsNewRootContentsAsBaseline() async throws {
        let recorder = CollectorRecorder()
        let service = makeService(recorder: recorder, latency: 0.2, stableInterval: 0.15)
        let movedURL = temporaryDirectory
            .deletingLastPathComponent()
            .appendingPathComponent(temporaryDirectory.lastPathComponent + "-moved")
        defer {
            service.stopSynchronously()
            try? FileManager.default.removeItem(at: movedURL)
        }

        service.start()
        try await waitForWatcher(service)

        try FileManager.default.moveItem(at: temporaryDirectory, to: movedURL)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        let preExistingURL = temporaryDirectory.appendingPathComponent("already-there.pdf")
        try Data("preexisting".utf8).write(to: preExistingURL)

        service.simulateEventsForTesting(
            paths: [temporaryDirectory.path],
            flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)]
        )
        XCTAssertTrue(service.isWatching, "root 变更后应重建监听流")

        try await Task.sleep(nanoseconds: 300_000_000)
        let early = await recorder.snapshot()
        XCTAssertTrue(early.isEmpty, "新目录里已有文件不应被收集: \(early)")

        let freshURL = temporaryDirectory.appendingPathComponent("after-root-change.pdf")
        try Data("fresh".utf8).write(to: freshURL)
        let collected = try await waitForCollected(recorder, count: 1)
        XCTAssertEqual(collected.map(\.lastPathComponent), ["after-root-change.pdf"])
        try await Task.sleep(nanoseconds: 250_000_000)
        let all = await recorder.snapshot()
        XCTAssertEqual(all.map(\.lastPathComponent), ["after-root-change.pdf"])
    }

    func testWatcherDeliversSeriallyInDiscoveryOrder() async throws {
        let probe = OrderedDeliveryProbe()
        let service = DownloadsAutoCollectService(
            directoryURL: temporaryDirectory,
            latency: 0.05,
            stableInterval: 0.15
        ) { urls in
            await probe.collect(urls)
        }
        defer { service.stopSynchronously() }

        service.start()
        try await waitForWatcher(service)

        let firstURL = temporaryDirectory.appendingPathComponent("first.pdf")
        try Data("one".utf8).write(to: firstURL)
        await probe.waitUntilFirstStarts()

        let secondURL = temporaryDirectory.appendingPathComponent("second.pdf")
        try Data("two".utf8).write(to: secondURL)
        try await Task.sleep(nanoseconds: 500_000_000)
        let whileBlocked = await probe.snapshot()
        XCTAssertEqual(whileBlocked, ["start:first.pdf"], "第二个文件必须等第一个交付完成")

        await probe.releaseFirstDelivery()
        let log = await waitForProbeLog(probe) { $0.count >= 4 }
        XCTAssertEqual(log, [
            "start:first.pdf", "end:first.pdf",
            "start:second.pdf", "end:second.pdf"
        ])
    }

    func testStopCancelsQueuedDeliveryInChain() async throws {
        let probe = OrderedDeliveryProbe()
        let service = DownloadsAutoCollectService(
            directoryURL: temporaryDirectory,
            latency: 0.05,
            stableInterval: 0.15
        ) { urls in
            await probe.collect(urls)
        }
        defer { service.stopSynchronously() }

        service.start()
        try await waitForWatcher(service)

        let firstURL = temporaryDirectory.appendingPathComponent("first.pdf")
        try Data("one".utf8).write(to: firstURL)
        await probe.waitUntilFirstStarts()

        let secondURL = temporaryDirectory.appendingPathComponent("second.pdf")
        try Data("two".utf8).write(to: secondURL)
        try await Task.sleep(nanoseconds: 500_000_000)

        service.stopSynchronously()
        await probe.releaseFirstDelivery()
        _ = await waitForProbeLog(probe) { $0.contains("end:first.pdf") }
        try await Task.sleep(nanoseconds: 250_000_000)
        let log = await probe.snapshot()
        XCTAssertEqual(log, ["start:first.pdf", "end:first.pdf"], "停止后排队中的交付不应执行")
    }

    func testStopClearsPendingFileBeforeItSettles() async throws {
        let recorder = CollectorRecorder()
        let service = makeService(recorder: recorder, latency: 0.05, stableInterval: 0.3)
        defer { service.stopSynchronously() }

        service.start()
        try await waitForWatcher(service)

        let pendingURL = temporaryDirectory.appendingPathComponent("pending.pdf")
        try Data("not ready".utf8).write(to: pendingURL)
        try await Task.sleep(nanoseconds: 60_000_000)
        service.stopSynchronously()

        try await assertNoCollection(recorder, duration: 0.6, message: "停止后待稳定文件不应继续交付")
    }

    func testRestartAfterStopStartsFreshChainWhileOldCollectorIsHung() async throws {
        let probe = OrderedDeliveryProbe()
        let service = DownloadsAutoCollectService(
            directoryURL: temporaryDirectory,
            latency: 0.05,
            stableInterval: 0.15
        ) { urls in
            await probe.collect(urls)
        }
        defer {
            service.stopSynchronously()
            Task { await probe.releaseFirstDelivery() }
        }

        service.start()
        try await waitForWatcher(service)
        let firstURL = temporaryDirectory.appendingPathComponent("first.pdf")
        try Data("one".utf8).write(to: firstURL)
        await probe.waitUntilFirstStarts()

        service.stopSynchronously()
        service.start()
        try await waitForWatcher(service)

        let secondURL = temporaryDirectory.appendingPathComponent("second.pdf")
        try Data("two".utf8).write(to: secondURL)
        let log = await waitForProbeLog(probe) { $0.contains("start:second.pdf") }
        await probe.releaseFirstDelivery()
        XCTAssertTrue(log.contains("start:second.pdf"), "重新启动后应启动新链，不必等待卡住的旧交付: \(log)")
        XCTAssertTrue(log.contains("end:second.pdf"), "第二个文件应完成交付: \(log)")
    }
}
