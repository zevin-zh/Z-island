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

/// Pure decisions behind auto-collecting new downloads into the shelf.
///
/// The filesystem watcher lives in `DownloadsAutoCollectService`; keeping the
/// eligibility, completion and merge rules here lets tests exercise every rule
/// without touching the real `~/Downloads` or the shared shelf.
enum ShelfAutoCollectLogic {
    /// Partial download extensions browsers and tools leave behind while writing.
    static let temporaryExtensions: Set<String> = [
        "download", "crdownload", "part", "tmp"
    ]

    struct FileMetadata: Equatable, Sendable {
        let name: String
        let isRegularFile: Bool
        let isHidden: Bool
    }

    /// Size and modification time observed at a point in time. A second
    /// observation with the same size and modification time after
    /// `requiredStableInterval` means the writer has gone quiet.
    struct StabilityState: Equatable, Sendable {
        let size: Int64
        let modifiedAt: Date?
        let observedAt: Date
    }

    struct StabilityOutcome: Equatable, Sendable {
        let state: StabilityState
        let isStable: Bool
    }

    /// Hidden files, non-regular entries and in-progress suffixes never enter the shelf.
    static func isEligible(_ metadata: FileMetadata) -> Bool {
        guard metadata.isRegularFile, !metadata.isHidden else { return false }
        let name = metadata.name
        guard !name.isEmpty, !name.hasPrefix(".") else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        guard !temporaryExtensions.contains(ext) else { return false }
        return true
    }

    /// Only files directly inside the watched folder count; nested folders can
    /// contain extracts or app data that the user never downloaded directly.
    static func isDirectChild(_ url: URL, of directory: URL) -> Bool {
        let parent = url.standardizedFileURL.deletingLastPathComponent().standardizedFileURL
        return parent.path == directory.standardizedFileURL.path
    }

    /// Feeds one observation into the stability check.
    ///
    /// A first sighting is never stable. While either size or modification time
    /// keeps changing the observation timestamp resets, so an in-place rewrite
    /// that keeps the same size is not accepted mid-write.
    static func evaluateStability(
        previous: StabilityState?,
        currentSize: Int64,
        currentModifiedAt: Date?,
        now: Date,
        requiredStableInterval: TimeInterval
    ) -> StabilityOutcome {
        guard let previous else {
            return StabilityOutcome(
                state: StabilityState(size: currentSize, modifiedAt: currentModifiedAt, observedAt: now),
                isStable: false
            )
        }
        guard previous.size == currentSize, previous.modifiedAt == currentModifiedAt else {
            return StabilityOutcome(
                state: StabilityState(size: currentSize, modifiedAt: currentModifiedAt, observedAt: now),
                isStable: false
            )
        }
        let isStable = now.timeIntervalSince(previous.observedAt) >= requiredStableInterval
        return StabilityOutcome(state: previous, isStable: isStable)
    }

    struct MergeResult {
        let added: [ShelfItem]
        let kept: [ShelfItem]
        let evicted: [ShelfItem]
    }

    /// Applies the same dedup (identityKey: path for files, content for
    /// text/links) and oldest-first max-limit trimming as a normal shelf add.
    @MainActor
    static func merge(
        existing: [ShelfItem],
        incoming: [ShelfItem],
        limit: Int = ShelfStateViewModel.maxItemCount
    ) -> MergeResult {
        guard !incoming.isEmpty else {
            return MergeResult(added: [], kept: existing, evicted: [])
        }

        var merged = existing
        var seen = Set(merged.map(\.identityKey))
        var added: [ShelfItem] = []
        for item in incoming where seen.insert(item.identityKey).inserted {
            merged.append(item)
            added.append(item)
        }
        guard !added.isEmpty else {
            return MergeResult(added: [], kept: existing, evicted: [])
        }

        let trimmed = ShelfStateViewModel.trimmingToLimit(merged, limit: limit)
        return MergeResult(added: added, kept: trimmed.kept, evicted: trimmed.evicted)
    }
}
