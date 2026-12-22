/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * Originally from boring.notch project
 * Modified and adapted for Atoll (DynamicIsland)
 * See NOTICE for details.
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

// Access model types
@_exported import struct Foundation.URL


final class ShelfPersistenceService {
    static let shared: ShelfPersistenceService = {
        let fm = FileManager.default
        let support = try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = (support ?? fm.temporaryDirectory).appendingPathComponent("DynamicIsland", isDirectory: true).appendingPathComponent("Shelf", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return ShelfPersistenceService(fileURL: dir.appendingPathComponent("items.json"))
    }()

    private let fileURL: URL
    private let debounceInterval: TimeInterval
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let queue = DispatchQueue(label: "com.atoll.shelf-persistence", qos: .utility)

    // All below are confined to `queue`.
    private var pendingItems: [ShelfItem]?
    private var scheduledFlush: DispatchWorkItem?
    private var flushGeneration: UInt64 = 0
    private var lastSavedData: Data?

    init(fileURL: URL, debounceInterval: TimeInterval = 0.4) {
        self.fileURL = fileURL
        self.debounceInterval = debounceInterval
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        decoder.dateDecodingStrategy = .iso8601
        encoder.dateEncodingStrategy = .iso8601
    }

    func load() -> [ShelfItem] {
        queue.sync {
            guard let data = try? Data(contentsOf: fileURL) else { return [] }
            lastSavedData = data

            // Try to decode as array first (normal case)
            if let items = try? decoder.decode([ShelfItem].self, from: data) {
                return items
            }

            // If array decoding fails, try to decode individual items
            do {
                // Parse as JSON array to get individual item data
                guard let jsonArray = try JSONSerialization.jsonObject(with: data) as? [Any] else {
                    print("⚠️ Shelf persistence file is not a valid JSON array")
                    return []
                }

                var validItems: [ShelfItem] = []
                var failedCount = 0

                for (index, jsonItem) in jsonArray.enumerated() {
                    do {
                        let itemData = try JSONSerialization.data(withJSONObject: jsonItem)
                        let item = try decoder.decode(ShelfItem.self, from: itemData)
                        validItems.append(item)
                    } catch {
                        failedCount += 1
                        print("⚠️ Failed to decode shelf item at index \(index): \(error.localizedDescription)")
                    }
                }

                if failedCount > 0 {
                    print("📦 Successfully loaded \(validItems.count) shelf items, discarded \(failedCount) corrupted items")
                }

                return validItems
            } catch {
                print("❌ Failed to parse shelf persistence file: \(error.localizedDescription)")
                return []
            }
        }
    }

    /// Schedules a debounced write of the latest snapshot. Encoding and disk I/O
    /// run on a utility queue; rapid mutations coalesce into a single write.
    func save(_ items: [ShelfItem]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.pendingItems = items
            self.flushGeneration &+= 1
            let generation = self.flushGeneration
            self.scheduledFlush?.cancel()

            let work = DispatchWorkItem { [weak self] in
                self?.flushScheduled(generation: generation)
            }
            self.scheduledFlush = work
            self.queue.asyncAfter(deadline: .now() + self.debounceInterval, execute: work)
        }
    }

    /// Writes any pending snapshot synchronously. Call on app termination so the
    /// latest shelf contents cannot be lost in the debounce window.
    func flush() {
        queue.sync {
            scheduledFlush?.cancel()
            scheduledFlush = nil
            flushGeneration &+= 1
            flushLocked()
        }
    }

    private func flushScheduled(generation: UInt64) {
        guard generation == flushGeneration else { return }
        scheduledFlush = nil
        flushLocked()
    }

    private func flushLocked() {
        guard let items = pendingItems else { return }
        do {
            let data = try encoder.encode(items)
            // Skip writes when the persisted bytes would not change at all.
            guard data != lastSavedData else {
                pendingItems = nil
                return
            }
            try data.write(to: fileURL, options: Data.WritingOptions.atomic)
            lastSavedData = data
            pendingItems = nil
        } catch {
            print("Failed to save shelf items: \(error.localizedDescription)")
        }
    }
}
