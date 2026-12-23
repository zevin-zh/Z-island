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

import Defaults
import XCTest

@testable import Z_island

/// 剪贴板列表的纯逻辑：搜索过滤、置顶优先分组、数量上限驱逐与置顶持久化。
@MainActor
final class ClipboardSearchAndPinTests: XCTestCase {
    private let historyKey = "ClipboardHistory"
    private let pinnedKey = "ClipboardPinnedItems"
    private var originalSetting = true
    private var originalHistory: Data?
    private var originalPinned: Data?
    private var originalManagerHistory: [ClipboardItem] = []
    private var originalManagerPinned: [ClipboardItem] = []
    private var temporaryDirectory: URL!

    override func setUp() {
        super.setUp()
        originalSetting = Defaults[.persistClipboardHistory]
        originalHistory = UserDefaults.standard.data(forKey: historyKey)
        originalPinned = UserDefaults.standard.data(forKey: pinnedKey)
        originalManagerHistory = ClipboardManager.shared.clipboardHistory
        originalManagerPinned = ClipboardManager.shared.pinnedItems

        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AtollClipboardSearchTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true
        )
        ClipboardManager.directoryOverride = temporaryDirectory

        ClipboardManager.shared.clipboardHistory = []
        ClipboardManager.shared.pinnedItems = []
    }

    override func tearDown() {
        if Defaults[.persistClipboardHistory] != originalSetting {
            Defaults[.persistClipboardHistory] = originalSetting
            // Let the Defaults observer finish while the directory is still temporary.
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        ClipboardManager.shared.clipboardHistory = originalManagerHistory
        ClipboardManager.shared.pinnedItems = originalManagerPinned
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

    private func textItem(_ text: String) -> ClipboardItem {
        ClipboardItem(stringData: text, type: .text)
    }

    private func pinned(_ item: ClipboardItem) -> ClipboardItem {
        var copy = item
        copy.isPinned = true
        return copy
    }

    private func restore(_ data: Data?, forKey key: String) {
        if let data {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // MARK: - Search

    func testSearchMatchesPreviewAndFullTextCaseInsensitively() {
        let item = textItem("Hello World of Swift Clipboard")

        XCTAssertTrue(ClipboardListFilter.matches(item, query: "swift clipboard"))
        XCTAssertTrue(ClipboardListFilter.matches(item, query: "HELLO"))
        XCTAssertTrue(ClipboardListFilter.matches(item, query: "world"))
        XCTAssertFalse(ClipboardListFilter.matches(item, query: "unrelated"))
    }

    func testSearchTrimsWhitespaceAndIgnoresDiacritics() {
        let item = textItem("Café résumé")

        XCTAssertTrue(ClipboardListFilter.matches(item, query: "  cafe  "))
        XCTAssertTrue(ClipboardListFilter.matches(item, query: "RESUME"))
    }

    func testEmptyOrWhitespaceQueryMatchesEverything() {
        let item = textItem("anything")

        XCTAssertTrue(ClipboardListFilter.matches(item, query: ""))
        XCTAssertTrue(ClipboardListFilter.matches(item, query: "   \n\t"))
        XCTAssertEqual(ClipboardListFilter.normalizedQuery("  hi  "), "hi")
    }

    func testSearchMatchesFileURLNameAndPath() {
        let item = ClipboardItem(fileURLs: ["file:///Users/test/Documents/Report-Final.pdf"])

        XCTAssertTrue(ClipboardListFilter.matches(item, query: "report-final"))
        XCTAssertTrue(ClipboardListFilter.matches(item, query: "Documents"))
        XCTAssertFalse(ClipboardListFilter.matches(item, query: "spreadsheet"))
    }

    func testSearchEscapeActionClearsQueryOrClosesPanel() {
        XCTAssertEqual(ClipboardSearchEscapeAction.forQuery("swift"), .clearQuery)
        XCTAssertEqual(ClipboardSearchEscapeAction.forQuery(""), .closePanel)
        XCTAssertEqual(ClipboardSearchEscapeAction.forQuery("   \n\t"), .closePanel)
    }

    func testSearchStateResetsWhenClipboardBecomesEmpty() {
        var query = "stale"
        var isSearchFocused = true

        ClipboardSearchState.resetIfEmpty(
            hasAnyItems: true,
            searchText: &query,
            isSearchFocused: &isSearchFocused
        )
        XCTAssertEqual(query, "stale")
        XCTAssertTrue(isSearchFocused)

        ClipboardSearchState.resetIfEmpty(
            hasAnyItems: false,
            searchText: &query,
            isSearchFocused: &isSearchFocused
        )
        XCTAssertEqual(query, "")
        XCTAssertFalse(isSearchFocused)
    }

    func testIsSearchingIgnoresWhitespaceOnlyQueries() {
        XCTAssertFalse(ClipboardListFilter.isSearching(""))
        XCTAssertFalse(ClipboardListFilter.isSearching("  \n\t"))
        XCTAssertTrue(ClipboardListFilter.isSearching(" swift "))
    }

    // MARK: - Sections

    func testPinnedItemsAreAlwaysVisibleEvenWhenNotMatchingSearch() {
        let pinnedItem = pinned(textItem("Alpha"))
        let regularItem = textItem("Beta")

        let matching = ClipboardListFilter.sections(
            pinned: [pinnedItem],
            history: [regularItem],
            query: "beta",
            category: .all
        )
        XCTAssertEqual(matching.pinned.map(\.id), [pinnedItem.id])
        XCTAssertEqual(matching.regular.map(\.id), [regularItem.id])

        let noMatch = ClipboardListFilter.sections(
            pinned: [pinnedItem],
            history: [regularItem],
            query: "zzz",
            category: .all
        )
        XCTAssertEqual(noMatch.pinned.map(\.id), [pinnedItem.id])
        XCTAssertTrue(noMatch.regular.isEmpty)
        XCTAssertFalse(noMatch.isEmpty)
    }

    func testPinnedItemsStayVisibleWhenCategoryDoesNotMatch() {
        let pinnedItem = pinned(textItem("Alpha"))
        let regularItem = ClipboardItem(stringData: "https://example.com", type: .url)

        let sections = ClipboardListFilter.sections(
            pinned: [pinnedItem],
            history: [regularItem],
            query: "",
            category: .link
        )

        XCTAssertEqual(sections.pinned.map(\.id), [pinnedItem.id])
        XCTAssertEqual(sections.regular.map(\.id), [regularItem.id])
    }

    func testCategoryFiltersRegularItems() {
        let text = textItem("plain")
        let link = ClipboardItem(stringData: "https://example.com", type: .url)
        let file = ClipboardItem(fileURLs: ["file:///tmp/a.txt"])

        let sections = ClipboardListFilter.sections(
            pinned: [],
            history: [text, link, file],
            query: "",
            category: .file
        )

        XCTAssertEqual(sections.regular.map(\.id), [file.id])
        XCTAssertTrue(sections.pinned.isEmpty)
    }

    func testPinnedItemsAreNotDuplicatedInRegularList() {
        let item = pinned(textItem("Alpha"))
        let sections = ClipboardListFilter.sections(
            pinned: [item],
            history: [item],
            query: "",
            category: .all
        )

        XCTAssertEqual(sections.pinned.map(\.id), [item.id])
        XCTAssertTrue(sections.regular.isEmpty)
    }

    func testStrayPinnedHistoryItemIsShownOnceInPinnedSection() {
        let strayPinned = pinned(textItem("Alpha"))
        let regular = textItem("Beta")

        let sections = ClipboardListFilter.sections(
            pinned: [],
            history: [strayPinned, regular],
            query: "",
            category: .all
        )

        XCTAssertEqual(sections.pinned.map(\.id), [strayPinned.id])
        XCTAssertEqual(sections.regular.map(\.id), [regular.id])
    }

    // MARK: - Category counts

    func testCategoryCountsRecomputeForSearchQuery() {
        let match = textItem("今天砸了核桃")
        let otherText = textItem("明天去公园")
        let link = ClipboardItem(stringData: "https://example.com/砸", type: .url)

        let all = ClipboardListFilter.categoryCounts(
            pinned: [],
            history: [match, otherText, link],
            query: ""
        )
        XCTAssertEqual(all[.all], 3)
        XCTAssertEqual(all[.text], 2)
        XCTAssertEqual(all[.link], 1)
        XCTAssertEqual(all[.image], 0)
        XCTAssertEqual(all[.file], 0)

        let filtered = ClipboardListFilter.categoryCounts(
            pinned: [],
            history: [match, otherText, link],
            query: "砸"
        )
        XCTAssertEqual(filtered[.all], 2)
        XCTAssertEqual(filtered[.text], 1)
        XCTAssertEqual(filtered[.link], 1)
        XCTAssertEqual(filtered[.image], 0)
        XCTAssertEqual(filtered[.file], 0)

        let textOnly = ClipboardListFilter.categoryCounts(
            pinned: [],
            history: [match, otherText, link],
            query: "核桃"
        )
        XCTAssertEqual(textOnly[.all], 1)
        XCTAssertEqual(textOnly[.text], 1)
        XCTAssertEqual(textOnly[.link], 0)
    }

    func testCategoryCountsAlwaysIncludePinnedItemsRegardlessOfQuery() {
        let pinnedItem = pinned(textItem("Alpha"))
        let matchingRegular = textItem("Beta report")
        let nonMatchingRegular = textItem("Gamma")

        let counts = ClipboardListFilter.categoryCounts(
            pinned: [pinnedItem],
            history: [matchingRegular, nonMatchingRegular],
            query: "beta"
        )

        // Pinned "Alpha" is still displayed even though it does not match "beta".
        XCTAssertEqual(counts[.all], 2)
        XCTAssertEqual(counts[.text], 2)
        XCTAssertEqual(counts[.link], 0)
    }

    func testCategoryCountsDoNotDoubleCountItemsInPinnedAndHistory() {
        let shared = pinned(textItem("Alpha"))
        let regular = textItem("Beta")

        let counts = ClipboardListFilter.categoryCounts(
            pinned: [shared],
            history: [shared, regular],
            query: ""
        )

        XCTAssertEqual(counts[.all], 2)
        XCTAssertEqual(counts[.text], 2)
    }

    func testCategoryCountsCountStrayPinnedHistoryItemOnce() {
        let strayPinned = pinned(textItem("Alpha"))
        let regular = textItem("Beta")

        let counts = ClipboardListFilter.categoryCounts(
            pinned: [],
            history: [strayPinned, regular],
            query: ""
        )

        XCTAssertEqual(counts[.all], 2)
        XCTAssertEqual(counts[.text], 2)
    }

    func testCategoryCountsDeduplicateDuplicateIDsWithinHistory() {
        let item = textItem("Alpha")

        let counts = ClipboardListFilter.categoryCounts(
            pinned: [],
            history: [item, item],
            query: ""
        )

        XCTAssertEqual(counts[.all], 1)
        XCTAssertEqual(counts[.text], 1)
    }

    func testCategoryCountsAllEqualsTotalCardsDisplayedBySections() {
        let pinnedItem = pinned(textItem("Pinned"))
        let shared = pinned(textItem("Shared"))
        let text = textItem("砸核桃")
        let link = ClipboardItem(stringData: "https://example.com/砸", type: .url)
        let file = ClipboardItem(fileURLs: ["file:///tmp/砸.txt"])
        let history = [shared, text, link, file]
        let pinnedItems = [pinnedItem, shared]

        for query in ["", "   ", "砸", "example", "zzz"] {
            let counts = ClipboardListFilter.categoryCounts(
                pinned: pinnedItems,
                history: history,
                query: query
            )
            let sections = ClipboardListFilter.sections(
                pinned: pinnedItems,
                history: history,
                query: query,
                category: .all
            )
            XCTAssertEqual(
                counts[.all],
                sections.pinned.count + sections.regular.count,
                "query: \(query)"
            )
        }
    }

    func testCategoryCountsMatchCategoryTypesForRtfAndUnknown() {
        let rtf = ClipboardItem(stringData: "rich", type: .rtf)
        let unknown = ClipboardItem(stringData: "???", type: .unknown)

        let counts = ClipboardListFilter.categoryCounts(
            pinned: [],
            history: [rtf, unknown],
            query: ""
        )

        // RTF counts as text; unknown only shows up under "all".
        XCTAssertEqual(counts[.all], 2)
        XCTAssertEqual(counts[.text], 1)
        XCTAssertEqual(counts[.link], 0)
        XCTAssertEqual(counts[.image], 0)
        XCTAssertEqual(counts[.file], 0)
    }

    // MARK: - Eviction

    func testTrimmingProtectsPinnedItemsBeyondTheLimit() {
        let first = textItem("first")
        let pinnedItem = pinned(textItem("kept"))
        let second = textItem("second")
        let third = textItem("third")

        let result = ClipboardHistoryPolicy.trimming(
            [first, pinnedItem, second, third],
            limit: 2
        )

        XCTAssertEqual(result.kept.map(\.id), [first.id, pinnedItem.id, second.id])
        XCTAssertEqual(result.evicted.map(\.id), [third.id])
    }

    func testTrimmingWithZeroLimitKeepsOnlyPinnedItems() {
        let regular = textItem("regular")
        let pinnedItem = pinned(textItem("pinned"))

        let result = ClipboardHistoryPolicy.trimming([regular, pinnedItem], limit: 0)

        XCTAssertEqual(result.kept.map(\.id), [pinnedItem.id])
        XCTAssertEqual(result.evicted.map(\.id), [regular.id])
    }

    func testTrimmingEvictsOldestUnpinnedAndPreservesOrder() {
        let items = (0..<5).map { textItem("item-\($0)") }

        let result = ClipboardHistoryPolicy.trimming(items, limit: 2)

        XCTAssertEqual(result.kept.map(\.preview), ["item-0", "item-1"])
        XCTAssertEqual(result.evicted.map(\.preview), ["item-2", "item-3", "item-4"])
    }

    func testTrimmingUnderLimitKeepsEverything() {
        let items = (0..<2).map { textItem("item-\($0)") }

        let result = ClipboardHistoryPolicy.trimming(items, limit: 5)

        XCTAssertEqual(result.kept.count, 2)
        XCTAssertTrue(result.evicted.isEmpty)
    }

    func testTrimmingNeverEvictsPinnedItemsAtAnyPosition() {
        let first = textItem("a")
        let pinned1 = pinned(textItem("p1"))
        let evicted = textItem("b")
        let pinned2 = pinned(textItem("p2"))
        let alsoEvicted = textItem("c")

        let result = ClipboardHistoryPolicy.trimming(
            [first, pinned1, evicted, pinned2, alsoEvicted],
            limit: 1
        )

        XCTAssertEqual(result.kept.map(\.id), [first.id, pinned1.id, pinned2.id])
        XCTAssertEqual(result.evicted.map(\.id), [evicted.id, alsoEvicted.id])
    }

    // MARK: - Codable compatibility

    func testLegacyJSONWithoutIDOrPinnedFlagDecodesAndRoundTrips() throws {
        let legacyHistory = """
        [
          {"type":"text","timestamp":0,"preview":"legacy","stringData":"legacy text"},
          {"type":"text","timestamp":1,"preview":"favorite","stringData":"favorite","isPinned":true}
        ]
        """
        let decoded = try JSONDecoder().decode(
            [ClipboardItem].self,
            from: Data(legacyHistory.utf8)
        )

        XCTAssertEqual(decoded.count, 2)
        XCTAssertFalse(decoded[0].isPinned)
        XCTAssertTrue(decoded[1].isPinned)
        XCTAssertNotEqual(decoded[0].id, decoded[1].id)

        let encoded = try JSONEncoder().encode(decoded)
        let objects = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [[String: Any]]
        )
        XCTAssertNotNil(objects[0]["id"])
        XCTAssertEqual(objects[0]["isPinned"] as? Bool, false)

        let roundTripped = try JSONDecoder().decode([ClipboardItem].self, from: encoded)
        XCTAssertEqual(roundTripped.map(\.id), decoded.map(\.id))
        XCTAssertEqual(roundTripped.map(\.isPinned), [false, true])

        // The pinned list shares ClipboardItem, so legacy pinned payloads must decode too.
        let legacyPinned = """
        [{"type":"text","timestamp":0,"preview":"favorite","stringData":"favorite","isPinned":true}]
        """
        let pinnedItems = try JSONDecoder().decode(
            [ClipboardItem].self,
            from: Data(legacyPinned.utf8)
        )
        XCTAssertEqual(pinnedItems.count, 1)
        XCTAssertTrue(pinnedItems[0].isPinned)
    }

    func testLoadingDefaultsDecodesPersistedListsAndNormalisesDuplicates() throws {
        Defaults[.persistClipboardHistory] = true
        let shared = textItem("shared")
        let duplicate = textItem("duplicate")
        let history = [shared, duplicate, duplicate]
        let pinnedItem = pinned(shared)
        UserDefaults.standard.set(try JSONEncoder().encode(history), forKey: historyKey)
        UserDefaults.standard.set(try JSONEncoder().encode([pinnedItem]), forKey: pinnedKey)

        let manager = ClipboardManager.shared
        manager.clipboardHistory = []
        manager.pinnedItems = []
        manager.loadHistoryFromDefaults()

        XCTAssertEqual(manager.pinnedItems.map(\.id), [shared.id])
        XCTAssertEqual(manager.pinnedItems.first?.isPinned, true)
        XCTAssertEqual(manager.clipboardHistory.map(\.id), [duplicate.id])
    }

    func testLoadingDefaultsDeduplicatesSameContentAcrossPinnedAndHistory() throws {
        Defaults[.persistClipboardHistory] = true
        let pinnedA = pinned(textItem("shared"))
        let pinnedB = pinned(textItem("shared"))
        let sharedHistory = textItem("shared")
        let duplicateA = textItem("repeat")
        let duplicateB = textItem("repeat")
        let unique = textItem("unique")
        UserDefaults.standard.set(
            try JSONEncoder().encode([sharedHistory, duplicateA, duplicateB, unique]),
            forKey: historyKey
        )
        UserDefaults.standard.set(
            try JSONEncoder().encode([pinnedA, pinnedB]),
            forKey: pinnedKey
        )

        let manager = ClipboardManager.shared
        manager.clipboardHistory = []
        manager.pinnedItems = []
        manager.loadHistoryFromDefaults()

        XCTAssertEqual(manager.pinnedItems.map(\.id), [pinnedA.id])
        XCTAssertEqual(manager.clipboardHistory.map(\.id), [duplicateA.id, unique.id])
    }

    // MARK: - Manager persistence

    func testPinningPersistsFlagAndUnpinningRestoresHistoryEntry() throws {
        let manager = ClipboardManager.shared
        let originalPinnedData = UserDefaults.standard.data(forKey: pinnedKey)
        let originalHistoryData = UserDefaults.standard.data(forKey: historyKey)
        let originalSetting = Defaults[.persistClipboardHistory]
        defer {
            restore(originalPinnedData, forKey: pinnedKey)
            restore(originalHistoryData, forKey: historyKey)
            Defaults[.persistClipboardHistory] = originalSetting
        }

        Defaults[.persistClipboardHistory] = true
        let item = textItem("pinned text")
        manager.clipboardHistory = [item]
        manager.pinnedItems = []

        manager.togglePin(for: item)

        XCTAssertTrue(manager.clipboardHistory.isEmpty)
        XCTAssertEqual(manager.pinnedItems.map(\.id), [item.id])
        XCTAssertEqual(manager.pinnedItems.first?.isPinned, true)

        let storedPinned = try XCTUnwrap(UserDefaults.standard.data(forKey: pinnedKey))
        let decodedPinned = try JSONDecoder().decode([ClipboardItem].self, from: storedPinned)
        XCTAssertEqual(decodedPinned.count, 1)
        XCTAssertEqual(decodedPinned.first?.isPinned, true)
        XCTAssertEqual(decodedPinned.first?.id, item.id)

        let storedItem = try XCTUnwrap(manager.pinnedItems.first)
        manager.togglePin(for: storedItem)

        XCTAssertTrue(manager.pinnedItems.isEmpty)
        XCTAssertEqual(manager.clipboardHistory.first?.id, item.id)
        XCTAssertEqual(manager.clipboardHistory.first?.isPinned, false)
    }

    func testUnpinStrayPinnedItemDoesNotDuplicateRows() {
        Defaults[.persistClipboardHistory] = false
        let manager = ClipboardManager.shared
        let strayPinned = pinned(textItem("stray"))
        let sameContent = textItem("stray")
        manager.pinnedItems = []
        manager.clipboardHistory = [strayPinned, sameContent]

        manager.unpinItem(strayPinned)

        XCTAssertTrue(manager.pinnedItems.isEmpty)
        XCTAssertEqual(manager.clipboardHistory.map(\.id), [strayPinned.id])
        XCTAssertEqual(manager.clipboardHistory.first?.isPinned, false)
    }

    func testUnpinDedupesAgainstPinnedItemsAndRemovesOrphanedImageFiles() throws {
        Defaults[.persistClipboardHistory] = true
        let manager = ClipboardManager.shared
        let png = Data("duplicate-pin-image".utf8)
        let first = pinned(ClipboardItem(imageData: png))
        let second = pinned(ClipboardItem(imageData: png))
        let staleHistory = ClipboardItem(imageData: png)

        let firstFile = try XCTUnwrap(first.imageFileName)
        let secondFile = try XCTUnwrap(second.imageFileName)
        let staleFile = try XCTUnwrap(staleHistory.imageFileName)
        XCTAssertNotEqual(firstFile, secondFile)

        manager.pinnedItems = [first, second]
        manager.clipboardHistory = [staleHistory]

        manager.unpinItem(first)

        XCTAssertTrue(manager.pinnedItems.isEmpty, "同内容的重复置顶项也应一起清理")
        XCTAssertEqual(manager.clipboardHistory.map(\.id), [first.id])
        XCTAssertEqual(manager.clipboardHistory.first?.isPinned, false)

        let directory = ClipboardManager.clipboardDataDirectory
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: directory.appendingPathComponent(firstFile).path),
            "未置顶条目仍引用的图片文件必须保留"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(secondFile).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(staleFile).path))
    }

    func testUnpinPinnedImageWithPersistenceOffDeletesFileAndKeepsBytesInMemory() throws {
        Defaults[.persistClipboardHistory] = false
        let manager = ClipboardManager.shared
        let png = Data("pin-session-only".utf8)
        let item = ClipboardItem(imageData: png)
        XCTAssertNil(item.imageFileName, "persistence off should start session-only")
        manager.clipboardHistory = [item]
        manager.pinnedItems = []

        manager.pinItem(item)
        let pinnedItem = try XCTUnwrap(manager.pinnedItems.first)
        let fileName = try XCTUnwrap(pinnedItem.imageFileName)
        let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        // Simulate a restart-free session that only has the file and the pin record.
        ClipboardItem.pruneInMemoryImages(keeping: [])

        manager.unpinItem(pinnedItem)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: fileURL.path),
            "unpinning under persistence-off should remove the pin-created file"
        )
        let unpinned = try XCTUnwrap(manager.clipboardHistory.first)
        XCTAssertEqual(unpinned.id, pinnedItem.id)
        XCTAssertNil(unpinned.imageFileName)
        XCTAssertEqual(unpinned.getImageData(), png, "bytes should stay available in memory")
    }

    func testDeletePinnedItemClearsPinStateAndDeletesFile() throws {
        Defaults[.persistClipboardHistory] = true
        let manager = ClipboardManager.shared
        let item = ClipboardItem(imageData: Data("delete-me".utf8))
        let fileName = try XCTUnwrap(item.imageFileName)
        let fileURL = ClipboardManager.clipboardDataDirectory.appendingPathComponent(fileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        manager.clipboardHistory = []
        manager.pinnedItems = []
        manager.pinItem(item)
        let pinnedItem = try XCTUnwrap(manager.pinnedItems.first)
        XCTAssertTrue(manager.clipboardHistory.isEmpty)

        manager.deleteItem(pinnedItem)

        XCTAssertTrue(manager.pinnedItems.isEmpty)
        XCTAssertTrue(manager.clipboardHistory.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    // MARK: - Hover Auto-Close

    func testOpenPanelIgnoresSpuriousHoverExitWhilePointerInsideWindow() {
        XCTAssertTrue(
            NotchHoverExitPolicy.shouldIgnoreHoverExit(
                notchState: .open,
                pointerInsideNotchWindow: true
            ),
            "typing in the search field must not close the open panel when the pointer is still inside"
        )
    }

    func testOpenPanelStillClosesWhenPointerLeavesWindow() {
        XCTAssertFalse(
            NotchHoverExitPolicy.shouldIgnoreHoverExit(
                notchState: .open,
                pointerInsideNotchWindow: false
            )
        )
    }

    func testClosedPanelDoesNotUseOpenHoverExitRetention() {
        XCTAssertFalse(
            NotchHoverExitPolicy.shouldIgnoreHoverExit(
                notchState: .closed,
                pointerInsideNotchWindow: true
            )
        )
    }
}
