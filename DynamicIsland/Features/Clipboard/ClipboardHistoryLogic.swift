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

import Foundation

/// Pure list logic for the clipboard panel: search, category filtering and the
/// pinned-first section split. Kept out of the view so it can be unit tested
/// without building SwiftUI state.
enum ClipboardListFilter {
    struct Sections {
        let pinned: [ClipboardItem]
        let regular: [ClipboardItem]

        var isEmpty: Bool { pinned.isEmpty && regular.isEmpty }
    }

    static func normalizedQuery(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isSearching(_ query: String) -> Bool {
        !normalizedQuery(query).isEmpty
    }

    /// Case- and diacritic-insensitive substring match over everything the card
    /// can show as text: preview, full copied string, and file URLs/names.
    static func matches(_ item: ClipboardItem, query: String) -> Bool {
        matches(item, normalizedQuery: normalizedQuery(query))
    }

    static func matches(_ item: ClipboardItem, normalizedQuery needle: String) -> Bool {
        guard !needle.isEmpty else { return true }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if item.preview.range(of: needle, options: options) != nil { return true }
        if let text = item.stringData, text.range(of: needle, options: options) != nil { return true }
        if let urls = item.fileURLs {
            for urlString in urls {
                if urlString.range(of: needle, options: options) != nil { return true }
                if let url = URL(string: urlString),
                   url.lastPathComponent.range(of: needle, options: options) != nil {
                    return true
                }
            }
        }
        return false
    }

    /// Distinct items for the active search, in display order: pinned items
    /// first (always visible), then unpinned history items matching the query.
    /// An item id that appears more than once is kept only once, as pinned.
    private static func visiblePool(
        pinned: [ClipboardItem],
        history: [ClipboardItem],
        query: String
    ) -> (pinned: [ClipboardItem], regular: [ClipboardItem]) {
        let needle = normalizedQuery(query)
        var seenIDs = Set<UUID>()
        var allPinned: [ClipboardItem] = []
        for item in pinned where seenIDs.insert(item.id).inserted {
            allPinned.append(item)
        }
        var regular: [ClipboardItem] = []
        for item in history {
            if item.isPinned {
                // Stray pinned item that only lives in history: still shown once as pinned.
                if seenIDs.insert(item.id).inserted {
                    allPinned.append(item)
                }
            } else if seenIDs.insert(item.id).inserted, matches(item, normalizedQuery: needle) {
                regular.append(item)
            }
        }
        return (allPinned, regular)
    }

    /// Pinned items are always returned untouched, regardless of the active
    /// search or category. The regular list honours both filters. An item that
    /// appears in both arrays is shown only once, as pinned.
    static func sections(
        pinned: [ClipboardItem],
        history: [ClipboardItem],
        query: String,
        category: ClipboardCategory
    ) -> Sections {
        let pool = visiblePool(pinned: pinned, history: history, query: query)
        let regular = pool.regular.filter { category.matches($0.type) }
        return Sections(pinned: pool.pinned, regular: regular)
    }

    /// Counts shown on the category chips for the active search query.
    ///
    /// Counting rule:
    /// - Pinned items are always visible (see `sections`), so they are always
    ///   part of the pool regardless of query and are counted once, under their
    ///   own type.
    /// - Unpinned history items count only when they match the query; items
    ///   whose id already appears in the pinned pool are skipped so an item in
    ///   both arrays is never counted twice.
    /// - `.all` is the size of that distinct pool, i.e. exactly the number of
    ///   cards the panel shows for the current query. Every other chip counts
    ///   the pool items whose type it matches (`.unknown` items only appear
    ///   under `.all`, matching `ClipboardCategory.matches`).
    static func categoryCounts(
        pinned: [ClipboardItem],
        history: [ClipboardItem],
        query: String
    ) -> [ClipboardCategory: Int] {
        let pool = visiblePool(pinned: pinned, history: history, query: query)
        let visible = pool.pinned + pool.regular
        var counts: [ClipboardCategory: Int] = [:]
        for chip in ClipboardCategory.allCases {
            counts[chip] = visible.reduce(0) { total, item in
                total + (chip.matches(item.type) ? 1 : 0)
            }
        }
        return counts
    }
}

/// What Escape should do while the clipboard search field is around.
enum ClipboardSearchEscapeAction: Equatable {
    case clearQuery
    case closePanel

    static func forQuery(_ query: String) -> ClipboardSearchEscapeAction {
        ClipboardListFilter.normalizedQuery(query).isEmpty ? .closePanel : .clearQuery
    }
}

/// Local search-field state rules for the clipboard panel.
enum ClipboardSearchState {
    static func resetIfEmpty(
        hasAnyItems: Bool,
        searchText: inout String,
        isSearchFocused: inout Bool
    ) {
        guard !hasAnyItems else { return }
        searchText = ""
        isSearchFocused = false
    }
}

/// History size-limit policy. Pinned items never count against the limit and
/// are never evicted; unpinned items keep the newest `limit` entries.
enum ClipboardHistoryPolicy {
    /// Preset limits offered in the menu-bar picker. Pinned items are exempt.
    static let limitPresets = [20, 50, 100, 200, 500]

    /// Floor applied by the manager so a tiny or invalid saved value cannot
    /// evict every unpinned item (including one just unpinned). The pure
    /// `trimming` below still honours an explicit 0 for callers that ask for it.
    static func effectiveLimit(_ limit: Int) -> Int {
        max(1, limit)
    }

    static func trimming(
        _ items: [ClipboardItem],
        limit: Int
    ) -> (kept: [ClipboardItem], evicted: [ClipboardItem]) {
        let effectiveLimit = max(0, limit)
        var kept: [ClipboardItem] = []
        var evicted: [ClipboardItem] = []
        var unpinnedKept = 0

        for item in items {
            if item.isPinned {
                kept.append(item)
            } else if unpinnedKept < effectiveLimit {
                kept.append(item)
                unpinnedKept += 1
            } else {
                evicted.append(item)
            }
        }

        return (kept, evicted)
    }

    /// Image files belonging to evicted items that no surviving history or
    /// pinned item still references. Pure counterpart of the file deletion in
    /// `ClipboardManager` so cleanup safety can be unit tested directly.
    static func orphanedImageFileNames(
        evicted: [ClipboardItem],
        kept: [ClipboardItem],
        pinned: [ClipboardItem]
    ) -> Set<String> {
        let candidates = Set(evicted.compactMap(\.imageFileName))
        let referenced = Set(kept.compactMap(\.imageFileName))
            .union(pinned.compactMap(\.imageFileName))
        return candidates.subtracting(referenced)
    }
}
