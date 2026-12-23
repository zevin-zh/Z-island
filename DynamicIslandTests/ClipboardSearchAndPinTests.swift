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
final class ClipboardSearchAndPinTests: XCTestCase {
    private func textItem(_ text: String) -> ClipboardItem {
        ClipboardItem(stringData: text, type: .text)
    }

    private func pinned(_ item: ClipboardItem) -> ClipboardItem {
        var copy = item
        copy.isPinned = true
        return copy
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

    // MARK: - Manager persistence

    @MainActor
    func testPinningPersistsFlagAndUnpinningRestoresHistoryEntry() throws {
        let manager = ClipboardManager.shared
        let existingHistory = manager.clipboardHistory
        let existingPinned = manager.pinnedItems
        let originalPinnedData = UserDefaults.standard.data(forKey: "ClipboardPinnedItems")
        let originalHistoryData = UserDefaults.standard.data(forKey: "ClipboardHistory")
        let originalSetting = Defaults[.persistClipboardHistory]

        defer {
            manager.clipboardHistory = existingHistory
            manager.pinnedItems = existingPinned
            restore(originalPinnedData, forKey: "ClipboardPinnedItems")
            restore(originalHistoryData, forKey: "ClipboardHistory")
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

        let storedPinned = try XCTUnwrap(UserDefaults.standard.data(forKey: "ClipboardPinnedItems"))
        let decodedPinned = try JSONDecoder().decode([ClipboardItem].self, from: storedPinned)
        XCTAssertEqual(decodedPinned.count, 1)
        XCTAssertEqual(decodedPinned.first?.isPinned, true)

        let storedItem = try XCTUnwrap(manager.pinnedItems.first)
        manager.togglePin(for: storedItem)

        XCTAssertTrue(manager.pinnedItems.isEmpty)
        XCTAssertEqual(manager.clipboardHistory.first?.id, item.id)
        XCTAssertEqual(manager.clipboardHistory.first?.isPinned, false)
    }

    private func restore(_ data: Data?, forKey key: String) {
        if let data {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
