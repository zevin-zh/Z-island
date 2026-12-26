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

import AppKit
import Foundation

/// Pure edge/cooldown policy for hover feedback on the closed island.
///
/// `pointerInsideRegion` must come from geometry (the closed hover hit area),
/// not SwiftUI's `onHover` callback, so false hover exits and re-renders cannot
/// manufacture a fresh rising edge.
struct HoverHapticTriggerPolicy {
    static let defaultCooldown: TimeInterval = 0.4

    let cooldown: TimeInterval
    private(set) var wasInsideRegion = false
    private(set) var lastTriggerTime: Date?

    init(cooldown: TimeInterval = Self.defaultCooldown) {
        self.cooldown = cooldown
    }

    /// Evaluates one pointer sample. Always updates edge state, even when gated,
    /// so entering while disabled/open/dragging does not fire later without a
    /// genuine exit and re-entry.
    mutating func evaluate(
        pointerInsideRegion: Bool,
        isIslandClosed: Bool,
        isFileDragActive: Bool,
        isScreenLocked: Bool,
        isEnabled: Bool,
        at now: Date = Date()
    ) -> Bool {
        let entered = pointerInsideRegion && !wasInsideRegion
        wasInsideRegion = pointerInsideRegion

        guard entered,
              isIslandClosed,
              !isFileDragActive,
              !isScreenLocked,
              isEnabled else { return false }

        if let lastTriggerTime,
           now.timeIntervalSince(lastTriggerTime) < cooldown {
            return false
        }

        lastTriggerTime = now
        return true
    }
}

/// Thin wrapper around AppKit's native haptic performer. All notch haptics
/// (hover, click and gestures) share this instance so their cooldown is global.
final class HapticFeedbackService {
    typealias Performer = (
        NSHapticFeedbackManager.FeedbackPattern,
        NSHapticFeedbackManager.PerformanceTime
    ) -> Void

    static let shared = HapticFeedbackService()
    static let minimumInterval: TimeInterval = 0.4

    private let minimumInterval: TimeInterval
    private let performer: Performer
    private var lastPerformedAt: Date?

    init(
        minimumInterval: TimeInterval = HapticFeedbackService.minimumInterval,
        performer: @escaping Performer = { pattern, time in
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: time)
        }
    ) {
        self.minimumInterval = minimumInterval
        self.performer = performer
    }

    /// Performs a crisp alignment tap immediately on Force Touch / Magic Trackpad.
    /// Returns false when suppressed by the shared minimum interval.
    @discardableResult
    func perform(
        pattern: NSHapticFeedbackManager.FeedbackPattern = .alignment,
        at now: Date = Date()
    ) -> Bool {
        if let lastPerformedAt,
           now.timeIntervalSince(lastPerformedAt) < minimumInterval {
            return false
        }

        lastPerformedAt = now
        performer(pattern, .now)
        return true
    }
}
