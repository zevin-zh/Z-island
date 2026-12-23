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
        stableInterval: TimeInterval = 0.15
    ) -> DownloadsAutoCollectService {
        DownloadsAutoCollectService(
            directoryURL: temporaryDirectory,
            latency: latency,
            stableInterval: stableInterval
        ) { urls in
            await recorder.record(urls)
        }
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
}
