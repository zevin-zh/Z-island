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

import CoreGraphics
import Foundation

/// Pure timing/size state machine for the two-stage hover expansion of the closed island.
///
/// - Preview toggle on (default): pointer enters -> immediate slight preview size (unless
///   reduced motion is on, which skips the stretch) -> full open at `max(0.5, minimumHoverDuration)`
///   measured from hover entry (never 0.3s + 0.5s stacked).
/// - Preview toggle off: legacy behaviour — full open after `minimumHoverDuration`, no preview.
///
/// Every arm/cancel bumps a monotonic token so a delayed `Task` that wakes up late can
/// never open after pointer exit, manual close, or a newer hover entry.
struct HoverPreviewPolicy {
    static let previewOpenDelay: TimeInterval = 0.5
    static let widthGrowthRatio: CGFloat = 0.28
    static let minWidthGrowth: CGFloat = 56
    static let maxWidthGrowth: CGFloat = 80
    static let heightGrowth: CGFloat = 8
    static let maxPreviewWidth: CGFloat = 380

    enum Stage: Equatable {
        case idle
        case armed(openAt: TimeInterval, previewSize: CGSize?, token: UInt64)
    }

    struct Schedule: Equatable {
        let delay: TimeInterval
        let previewSize: CGSize?
        let token: UInt64
    }

    private(set) var stage: Stage = .idle
    private(set) var generation: UInt64 = 0

    var isArmed: Bool {
        if case .armed = stage { return true }
        return false
    }

    /// Modest pill growth: +28% width clamped to [56, 80]pt, +8pt height.
    /// Never narrower than the closed island and never wider than `maximumWidth`
    /// (the container/window budget passed by the caller).
    static func previewTargetSize(
        closedSize: CGSize,
        maximumWidth: CGFloat = Self.maxPreviewWidth
    ) -> CGSize {
        let growth = min(
            Self.maxWidthGrowth,
            max(Self.minWidthGrowth, closedSize.width * Self.widthGrowthRatio)
        )
        let budget = min(Self.maxPreviewWidth, maximumWidth)
        let width = max(closedSize.width, min(closedSize.width + growth, budget))
        return CGSize(width: width, height: closedSize.height + Self.heightGrowth)
    }

    static func openDelay(previewEnabled: Bool, minimumHoverDuration: TimeInterval) -> TimeInterval {
        let base = max(0, minimumHoverDuration)
        return previewEnabled ? max(Self.previewOpenDelay, base) : base
    }

    /// Arms hover entry. Idempotent while already armed so duplicate `.onHover(true)` /
    /// pointer-poll callbacks for one continuous hover do not push out the 0.5s deadline.
    mutating func beginHover(
        at now: TimeInterval,
        closedSize: CGSize,
        maximumWidth: CGFloat = Self.maxPreviewWidth,
        previewEnabled: Bool,
        minimumHoverDuration: TimeInterval,
        reducedMotion: Bool
    ) -> Schedule {
        if case .armed(let openAt, let previewSize, let token) = stage {
            return Schedule(delay: max(0, openAt - now), previewSize: previewSize, token: token)
        }

        generation &+= 1
        let token = generation
        let delay = Self.openDelay(
            previewEnabled: previewEnabled,
            minimumHoverDuration: minimumHoverDuration
        )
        // Reduced motion skips the visual stretch and just waits cleanly; the open
        // deadline is still 0.5s (or larger configured minimumHoverDuration).
        let previewSize: CGSize? = (previewEnabled && !reducedMotion)
            ? Self.previewTargetSize(closedSize: closedSize, maximumWidth: maximumWidth)
            : nil
        stage = .armed(openAt: now + delay, previewSize: previewSize, token: token)
        return Schedule(delay: delay, previewSize: previewSize, token: token)
    }

    /// One-shot check: only the live token, after its deadline, with the pointer still
    /// inside the hover region and open conditions holding, may trigger open.
    mutating func shouldOpen(
        at now: TimeInterval,
        token: UInt64,
        pointerInsideHoverArea: Bool,
        canOpen: Bool
    ) -> Bool {
        guard case .armed(let openAt, _, let expectedToken) = stage,
              token == expectedToken,
              token == generation,
              now >= openAt - 1e-6,
              pointerInsideHoverArea,
              canOpen else {
            return false
        }
        stage = .idle
        return true
    }

    /// Cancels pending open and invalidates outstanding task tokens.
    /// Always returns `nil` so callers can also use it as the reverted preview size.
    @discardableResult
    mutating func cancel() -> CGSize? {
        generation &+= 1
        stage = .idle
        return nil
    }
}
