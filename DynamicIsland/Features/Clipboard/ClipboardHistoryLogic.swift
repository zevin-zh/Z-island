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

    /// Pinned items are always returned untouched, regardless of the active
    /// search or category. The regular list honours both filters. An item that
    /// appears in both arrays is shown only once, as pinned.
    static func sections(
        pinned: [ClipboardItem],
        history: [ClipboardItem],
        query: String,
        category: ClipboardCategory
    ) -> Sections {
        let pinnedIDs = Set(pinned.map(\.id))
        let strayPinned = history.filter { $0.isPinned && !pinnedIDs.contains($0.id) }
        let allPinned = pinned + strayPinned
        let allPinnedIDs = Set(allPinned.map(\.id))
        let needle = normalizedQuery(query)

        let regular = history.filter { item in
            guard !item.isPinned, !allPinnedIDs.contains(item.id) else { return false }
            return category.matches(item.type) && matches(item, normalizedQuery: needle)
        }

        return Sections(pinned: allPinned, regular: regular)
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
}
