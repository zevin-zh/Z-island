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

import CoreGraphics
import Foundation

/// A display's geometry and notch descriptors, extracted from `NSScreen` so
/// placement, sizing and hit-testing decisions can be tested without monitors.
struct DisplayGeometryProfile: Equatable {
    let frame: CGRect
    let visibleFrame: CGRect
    let safeAreaTop: CGFloat
    let auxiliaryTopLeftWidth: CGFloat?
    let auxiliaryTopRightWidth: CGFloat?

    init(
        frame: CGRect,
        visibleFrame: CGRect? = nil,
        safeAreaTop: CGFloat = 0,
        auxiliaryTopLeftWidth: CGFloat? = nil,
        auxiliaryTopRightWidth: CGFloat? = nil
    ) {
        self.frame = frame
        self.visibleFrame = visibleFrame ?? frame
        self.safeAreaTop = safeAreaTop
        self.auxiliaryTopLeftWidth = auxiliaryTopLeftWidth
        self.auxiliaryTopRightWidth = auxiliaryTopRightWidth
    }

    var hasPhysicalNotch: Bool {
        safeAreaTop > 0
    }

    /// Height reserved by the system menu bar at the top of the display.
    var menuBarHeight: CGFloat {
        max(0, frame.maxY - visibleFrame.maxY)
    }
}

/// How the closed/open island is shaped on a particular display.
enum DisplayIslandRenderingMode: Equatable {
    /// Notch silhouette anchored to the top edge (also used by notched Macs).
    case standardNotch
    /// Floating pill, only available on displays without a physical notch.
    case dynamicIsland
}

/// User-configurable metrics that feed the closed-notch size calculation.
struct NotchMetricsPreferences: Equatable {
    var closedNotchWidth: CGFloat = 150
    var notchHeight: CGFloat = 32
    var nonNotchHeight: CGFloat = 32
    var notchHeightMode: WindowHeightMode = .matchRealNotchSize
    var nonNotchHeightMode: WindowHeightMode = .matchMenuBar
    var customizePhysicalNotchWidth: Bool = false
}

/// Pure geometry and visibility decisions for notched and non-notched displays.
enum ExternalDisplayLayout {
    static let standardTopScreenBleed: CGFloat = 4
    static let dynamicIslandTopOffset: CGFloat = 6
    static let dynamicIslandShadowInset: CGFloat = 14
    static let closedHitAreaVerticalPadding: CGFloat = 6
    static let closedHitAreaHorizontalPadding: CGFloat = 24
    static let closedHitAreaMinimumWidth: CGFloat = 96
    static let hoverGrowth: CGFloat = 8
    static let dragOpenMinimumSize = CGSize(width: 120, height: 24)
    static let dragOpenInset: CGFloat = 4
    static let hiddenActivationHorizontalPadding: CGFloat = 16
    static let hiddenActivationMinimumHeight: CGFloat = 14

    static func renderingMode(
        hasPhysicalNotch: Bool,
        externalStyle: ExternalDisplayStyle
    ) -> DisplayIslandRenderingMode {
        // Physical-notch screens always keep the standard notch shape.
        guard !hasPhysicalNotch else { return .standardNotch }
        return externalStyle == .dynamicIsland ? .dynamicIsland : .standardNotch
    }

    static func topScreenBleed(for mode: DisplayIslandRenderingMode) -> CGFloat {
        mode == .dynamicIsland ? 0 : standardTopScreenBleed
    }

    static func topOffset(for mode: DisplayIslandRenderingMode) -> CGFloat {
        mode == .dynamicIsland ? dynamicIslandTopOffset : 0
    }

    /// Window size adjustment for the chosen presentation: pill mode reserves a
    /// floating top gap and shadow margins, notch mode extends above the screen.
    static func adjustedWindowSize(
        base: CGSize,
        mode: DisplayIslandRenderingMode
    ) -> CGSize {
        var adjusted = base
        if mode == .dynamicIsland {
            adjusted.width += dynamicIslandShadowInset * 2
            adjusted.height += dynamicIslandTopOffset
        } else {
            adjusted.height += standardTopScreenBleed
        }
        return adjusted
    }

    static func closedNotchSize(
        profile: DisplayGeometryProfile,
        preferences: NotchMetricsPreferences
    ) -> CGSize {
        var notchWidth = preferences.closedNotchWidth

        if let leftWidth = profile.auxiliaryTopLeftWidth,
           let rightWidth = profile.auxiliaryTopRightWidth {
            notchWidth = profile.frame.width - leftWidth - rightWidth + 4
            if preferences.customizePhysicalNotchWidth {
                notchWidth = preferences.closedNotchWidth
            }
        }

        let notchHeight: CGFloat
        if profile.hasPhysicalNotch {
            switch preferences.notchHeightMode {
            case .matchRealNotchSize:
                notchHeight = profile.safeAreaTop
            case .matchMenuBar:
                notchHeight = profile.menuBarHeight
            case .custom:
                notchHeight = preferences.notchHeight
            }
        } else {
            switch preferences.nonNotchHeightMode {
            case .matchMenuBar:
                notchHeight = profile.menuBarHeight
            case .matchRealNotchSize, .custom:
                notchHeight = preferences.nonNotchHeight
            }
        }

        return CGSize(width: notchWidth, height: notchHeight)
    }

    /// Frame of the top-centred panel on a display. `clampToScreen` mirrors the
    /// resize path, which prevents oversized panels from spilling past edges.
    static func windowFrame(
        windowSize: CGSize,
        profile: DisplayGeometryProfile,
        mode: DisplayIslandRenderingMode,
        clampToScreen: Bool
    ) -> CGRect {
        let topBleed = topScreenBleed(for: mode)
        let width = clampToScreen
            ? min(windowSize.width, profile.frame.width).rounded()
            : windowSize.width.rounded()
        let maxHeight = profile.frame.height + topBleed
        let height = clampToScreen
            ? min(windowSize.height, maxHeight).rounded()
            : windowSize.height.rounded()
        let x = (profile.frame.midX - width / 2).rounded()
        let y = (profile.frame.maxY + topBleed - height).rounded()
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Closed-state hover/click hit region. `menuBarClearanceOffset` matches the
    /// horizontal shift used by the rendered content.
    static func closedHitArea(
        profile: DisplayGeometryProfile,
        closedNotchSize: CGSize,
        closedHeight: CGFloat,
        isHovering: Bool,
        clearanceOffset: CGFloat
    ) -> CGRect {
        let hoverHeight = closedHeight + (isHovering ? hoverGrowth : 0)
        let rawWidth = max(closedNotchSize.width + (isHovering ? hoverGrowth : 0), closedHitAreaMinimumWidth)
        let height = hoverHeight + closedHitAreaVerticalPadding
        let width = rawWidth + closedHitAreaHorizontalPadding
        let x = profile.frame.midX - width / 2 + clearanceOffset
        let y = profile.frame.maxY - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Region around the visible island accepted as a file drag target.
    static func dragOpenRegion(
        profile: DisplayGeometryProfile,
        closedNotchSize: CGSize,
        mode: DisplayIslandRenderingMode,
        clearanceOffset: CGFloat
    ) -> CGRect {
        let width = max(closedNotchSize.width, dragOpenMinimumSize.width)
        let height = max(closedNotchSize.height, dragOpenMinimumSize.height)
        let topOffset = topOffset(for: mode)
        let rect = CGRect(
            x: profile.frame.midX - width / 2 + clearanceOffset,
            y: profile.frame.maxY - topOffset - height,
            width: width,
            height: height
        )
        return rect.insetBy(dx: -dragOpenInset, dy: -dragOpenInset)
    }

    /// Top-edge strip used to reveal an island hidden by "hide until hover".
    static func hiddenHoverActivationRect(
        profile: DisplayGeometryProfile,
        closedNotchSize: CGSize,
        zeroHeightHoverPadding: CGFloat,
        clearanceOffset: CGFloat
    ) -> CGRect {
        let width = closedNotchSize.width + hiddenActivationHorizontalPadding
        let height = max(closedNotchSize.height + zeroHeightHoverPadding, hiddenActivationMinimumHeight)
        let x = profile.frame.midX - width / 2 + clearanceOffset
        let y = profile.frame.maxY - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func shouldHideUntilHover(
        preferenceEnabled: Bool,
        hasPhysicalNotch: Bool,
        isClosed: Bool,
        isSneakPeekVisible: Bool
    ) -> Bool {
        preferenceEnabled
            && !hasPhysicalNotch
            && isClosed
            && !isSneakPeekVisible
    }
}
