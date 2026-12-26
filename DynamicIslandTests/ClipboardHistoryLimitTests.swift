/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import Defaults
import XCTest

@testable import Z_island

/// Clipboard history limit: default 50, immediate runtime trim, pinned items and
/// their image files protected, and trimming on load. Uses a temporary
/// `directoryOverride` and restores UserDefaults/singleton state afterwards.
@MainActor
final class ClipboardHistoryLimitTests: XCTestCase {
    private let limitKey = "clipboardHistorySize"
    private let historyKey = "ClipboardHistory"
    private let pinnedKey = "ClipboardPinnedItems"

    private var originalRawLimit: Any?
    private var originalPersistSetting = true
    private var originalHistory: Data?
    private var originalPinned: Data?
    private var originalManagerHistory: [ClipboardItem] = []
    private var originalManagerPinned: [ClipboardItem] = []
    private var temporaryDirectory: URL!

    override func setUp() {
        super.setUp()
        originalRawLimit = UserDefaults.standard.object(forKey: limitKey)
        originalPersistSetting = Defaults[.persistClipboardHistory]
        originalHistory = UserDefaults.standard.data(forKey: historyKey)
        originalPinned = UserDefaults.standard.data(forKey: pinnedKey)
        let manager = ClipboardManager.shared
        originalManagerHistory = manager.clipboardHistory
        originalManagerPinned = manager.pinnedItems

        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AtollClipboardLimitTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: temporaryDirectory, withIntermediateDirectories: true
        )
        ClipboardManager.directoryOverride = temporaryDirectory

        Defaults[.persistClipboardHistory] = true
        manager.clipboardHistory = []
        manager.pinnedItems = []
        pumpRunLoop()
    }

    override func tearDown() {
        let manager = ClipboardManager.shared
        // Restore the limit while the manager still holds disposable test items,
        // and let the Defaults observer finish before restoring real history.
        if let originalLimit = originalRawLimit as? Int {
            Defaults[.clipboardHistorySize] = originalLimit
        } else {
            UserDefaults.standard.removeObject(forKey: limitKey)
        }
        pumpRunLoop()
        Defaults[.persistClipboardHistory] = originalPersistSetting
        pumpRunLoop()

        manager.clipboardHistory = originalManagerHistory
        manager.pinnedItems = originalManagerPinned
        ClipboardItem.pruneInMemoryImages(
            keeping: Set(originalManagerHistory.map(\.id)).union(originalManagerPinned.map(\.id))
        )
        restore(originalHistory, forKey: historyKey)
        restore(originalPinned, forKey: pinnedKey)

        ClipboardManager.directoryOverride = nil
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
        temporaryDirectory = nil
        super.tearDown()
    }

    private func restore(_ data: Data?, forKey key: String) {
        if let data {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func pumpRunLoop(_ interval: TimeInterval = 0.05) {
        RunLoop.current.run(until: Date().addingTimeInterval(interval))
    }

    private func waitUntil(timeout: TimeInterval = 2.0, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func textItem(_ text: String) -> ClipboardItem {
        ClipboardItem(stringData: text, type: .text)
    }

    /// A text item (unique content so load-time deduplication never merges it)
    /// carrying a real file in the temporary directory to verify deletion.
    private func itemWithFile(_ label: String) -> (item: ClipboardItem, fileName: String) {
        var item = textItem(label)
        let fileName = "limit_test_\(label).png"
        try? Data(label.utf8).write(
            to: ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
        )
        item.imageFileName = fileName
        return (item, fileName)
    }

    private func fileExists(_ fileName: String) -> Bool {
        FileManager.default.fileExists(
            atPath: ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName).path
        )
    }

    // MARK: - Default and presets

    func testDefaultLimitIs50WhenKeyIsAbsent() {
        UserDefaults.standard.removeObject(forKey: limitKey)
        XCTAssertEqual(Defaults[.clipboardHistorySize], 50)
    }

    func testExplicitNonDefaultValueIsNotOverwritten() {
        Defaults[.clipboardHistorySize] = 100
        XCTAssertEqual(Defaults[.clipboardHistorySize], 100)
    }

    func testMenuPresetsAreSensibleAndIncludeNewDefault() {
        XCTAssertEqual(ClipboardHistoryPolicy.limitPresets, [20, 50, 100, 200, 500])
        XCTAssertTrue(ClipboardHistoryPolicy.limitPresets.contains(Defaults[.clipboardHistorySize]))
    }

    func testEffectiveLimitClampsNonPositiveValuesToOne() {
        XCTAssertEqual(ClipboardHistoryPolicy.effectiveLimit(0), 1)
        XCTAssertEqual(ClipboardHistoryPolicy.effectiveLimit(-5), 1)
        XCTAssertEqual(ClipboardHistoryPolicy.effectiveLimit(20), 20)
    }

    // MARK: - Pure eviction file logic

    func testOrphanedImageFileNamesOnlyReturnsUnreferencedEvictedFiles() {
        var evictedA = textItem("evictedA")
        evictedA.imageFileName = "evicted-a.png"
        var evictedShared = textItem("evictedShared")
        evictedShared.imageFileName = "shared-with-pinned.png"
        var kept = textItem("kept")
        kept.imageFileName = "kept.png"
        var pinnedItem = textItem("pinned")
        pinnedItem.imageFileName = "pinned.png"
        var pinnedShared = textItem("pinnedShared")
        pinnedShared.imageFileName = "shared-with-pinned.png"

        let orphans = ClipboardHistoryPolicy.orphanedImageFileNames(
            evicted: [evictedA, evictedShared],
            kept: [kept],
            pinned: [pinnedItem, pinnedShared]
        )

        XCTAssertEqual(orphans, ["evicted-a.png"])
        XCTAssertFalse(orphans.contains("pinned.png"))
        XCTAssertFalse(orphans.contains("shared-with-pinned.png"))
        XCTAssertFalse(orphans.contains("kept.png"))
    }

    // MARK: - Runtime limit changes

    func testLoweringLimitViaDefaultsTrimsImmediatelyAndPreservesPinned() {
        let manager = ClipboardManager.shared
        Defaults[.clipboardHistorySize] = 50
        pumpRunLoop()

        let unpinned = (0..<30).map { textItem("item-\($0)") }
        var pinnedItem = textItem("pinned-1")
        pinnedItem.isPinned = true
        var pinnedItem2 = textItem("pinned-2")
        pinnedItem2.isPinned = true
        manager.pinnedItems = [pinnedItem, pinnedItem2]
        manager.clipboardHistory = unpinned

        // Same write the menu picker's @Default binding performs.
        Defaults[.clipboardHistorySize] = 20
        waitUntil { manager.clipboardHistory.count == 20 }

        XCTAssertEqual(manager.clipboardHistory.map(\.id), unpinned.prefix(20).map(\.id))
        XCTAssertEqual(manager.pinnedItems.map(\.id), [pinnedItem.id, pinnedItem2.id])

        if let storedData = UserDefaults.standard.data(forKey: historyKey),
           let stored = try? JSONDecoder().decode([ClipboardItem].self, from: storedData) {
            XCTAssertEqual(stored.count, 20)
        } else {
            XCTFail("Trimmed history should be persisted immediately")
        }
    }

    func testLoweringLimitDeletesEvictedImageFilesButKeepsPinnedAndKeptFiles() {
        let manager = ClipboardManager.shared
        Defaults[.clipboardHistorySize] = 50
        pumpRunLoop()

        let entries = (0..<5).map { itemWithFile("img-\($0)") }
        let pinnedEntry = itemWithFile("pinned-img")
        manager.clipboardHistory = entries.map(\.item)
        manager.pinnedItems = [pinnedEntry.item]
        for entry in entries { XCTAssertTrue(fileExists(entry.fileName)) }
        XCTAssertTrue(fileExists(pinnedEntry.fileName))

        Defaults[.clipboardHistorySize] = 2
        waitUntil { manager.clipboardHistory.count == 2 }

        XCTAssertEqual(manager.clipboardHistory.map(\.id), [entries[0].item.id, entries[1].item.id])
        XCTAssertTrue(fileExists(entries[0].fileName))
        XCTAssertTrue(fileExists(entries[1].fileName))
        for evicted in entries.dropFirst(2) {
            XCTAssertFalse(fileExists(evicted.fileName), "Evicted unpinned image file must be deleted")
        }
        XCTAssertTrue(fileExists(pinnedEntry.fileName), "Pinned image file must never be deleted")
        XCTAssertEqual(manager.pinnedItems.count, 1)
    }

    func testTinyOrZeroLimitDoesNotEvictEveryUnpinnedItem() {
        let manager = ClipboardManager.shared
        Defaults[.clipboardHistorySize] = 10
        pumpRunLoop()
        let unpinned = (0..<3).map { textItem("survivor-\($0)") }
        manager.clipboardHistory = unpinned

        Defaults[.clipboardHistorySize] = 0
        waitUntil { manager.clipboardHistory.count == 1 }

        XCTAssertEqual(manager.clipboardHistory.map(\.id), [unpinned[0].id])
    }

    // MARK: - Load trimming

    func testLoadHistoryFromDefaultsTrimsOversizedHistoryAndCleansFiles() throws {
        let manager = ClipboardManager.shared
        Defaults[.clipboardHistorySize] = 20
        pumpRunLoop()

        let entries = (0..<25).map { itemWithFile("load-\($0)") }
        var pinnedItem = textItem("kept-pinned")
        pinnedItem.isPinned = true
        let pinnedWithFile = itemWithFile("pinned-on-load")
        var pinnedImageHolder = pinnedWithFile.item
        pinnedImageHolder.isPinned = true

        UserDefaults.standard.set(
            try JSONEncoder().encode(entries.map(\.item)),
            forKey: historyKey
        )
        UserDefaults.standard.set(
            try JSONEncoder().encode([pinnedItem, pinnedImageHolder]),
            forKey: pinnedKey
        )
        manager.clipboardHistory = []
        manager.pinnedItems = []

        manager.loadHistoryFromDefaults()

        XCTAssertEqual(manager.clipboardHistory.count, 20)
        XCTAssertEqual(manager.clipboardHistory.map(\.id), entries.prefix(20).map { $0.item.id })
        XCTAssertEqual(manager.pinnedItems.count, 2)
        for entry in entries.prefix(20) {
            XCTAssertTrue(fileExists(entry.fileName))
        }
        for evicted in entries.dropFirst(20) {
            XCTAssertFalse(fileExists(evicted.fileName), "Load-trimmed unpinned image file must be removed")
        }
        XCTAssertTrue(fileExists(pinnedWithFile.fileName), "Pinned image file must survive load trimming")

        let storedData = try XCTUnwrap(UserDefaults.standard.data(forKey: historyKey))
        let stored = try JSONDecoder().decode([ClipboardItem].self, from: storedData)
        XCTAssertEqual(stored.count, 20)
    }
}
