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

import Defaults
import Foundation
import SwiftUI

let downloadSneakSize: CGSize = .init(width: 65, height: 1)
let batterySneakSize: CGSize = .init(width: 160, height: 1)


// MARK: - Unified Open Size

let unifiedOpenNotchBaseWidth: CGFloat = 540
let unifiedOpenNotchHeight: CGFloat = 184
let unifiedMinimumOpenNotchWidth: CGFloat = 420
let unifiedOpenNotchScreenMargin: CGFloat = 60

/// Single unified open size shared by both standard notch and Dynamic Island
/// pill presentations. Clamped on narrow screens so it never crowds the edges.
func unifiedOpenNotchSize(screenWidth: CGFloat?) -> CGSize {
    guard let screenWidth, screenWidth > 0 else {
        return CGSize(width: unifiedOpenNotchBaseWidth, height: unifiedOpenNotchHeight)
    }
    let width = max(
        unifiedMinimumOpenNotchWidth,
        min(unifiedOpenNotchBaseWidth, screenWidth - unifiedOpenNotchScreenMargin)
    )
    return CGSize(width: width, height: unifiedOpenNotchHeight)
}

var openNotchSize: CGSize {
    unifiedOpenNotchSize(screenWidth: NSScreen.main?.frame.width)
}

/// Headroom the extension tabs may grow beyond the base open height.
let notchAdditionalRowHeadroom: CGFloat = 132
let notchShadowPadding: CGFloat = 16

let cornerRadiusInsets: (opened: (top: CGFloat, bottom: CGFloat), closed: (top: CGFloat, bottom: CGFloat)) = (opened: (top: 20, bottom: 24), closed: (top: 6, bottom: 14))

/// Height of the inline lyrics line shown under the artist name on the home tab.
///
/// The player column is laid out inside a greedy `GeometryReader`, so the lyrics
/// line takes its space out of the gap above the transport controls instead of
/// growing the notch. Handing that height back keeps the controls from being
/// crowded when lyrics are on.

func addShadowPadding(to size: CGSize) -> CGSize {
    CGSize(width: size.width, height: size.height + notchShadowPadding)
}

/// Determines whether a specific screen should render the Dynamic Island pill
/// shape instead of the standard notch shape.
///
/// Returns `true` only when ALL of these conditions are met:
/// 1. The user has selected `.dynamicIsland` in `externalDisplayStyle`
/// 2. The screen does NOT have a physical notch (safeAreaInsets.top == 0)
///
/// Screens with a physical notch always use the standard notch shape.
func shouldUseDynamicIslandMode(for screenName: String?) -> Bool {
    guard let screen = resolvedScreen(named: screenName) else {
        // No screen found — fallback to standard notch
        return false
    }

    let mode = ExternalDisplayLayout.renderingMode(
        hasPhysicalNotch: screen.safeAreaInsets.top > 0,
        externalStyle: Defaults[.externalDisplayStyle]
    )
    return mode == .dynamicIsland
}

/// Resolves a screen by name, or falls back to the main screen when no name is
/// given. A named screen that is no longer attached resolves to `nil`.
private func resolvedScreen(named screenName: String?) -> NSScreen? {
    if let screenName {
        return NSScreen.screens.first(where: { $0.localizedName == screenName })
    }
    return NSScreen.main
}

extension DisplayGeometryProfile {
    init(screen: NSScreen) {
        self.init(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryTopLeftWidth: screen.auxiliaryTopLeftArea?.width,
            auxiliaryTopRightWidth: screen.auxiliaryTopRightArea?.width
        )
    }
}

/// Corner radius insets for the Dynamic Island pill shape.
/// - closed: half the closed notch height for a true capsule look
/// - opened: generous radius for smooth expanded pill
let dynamicIslandPillCornerRadiusInsets: (opened: CGFloat, closed: CGFloat) = (
    opened: 24,
    closed: 16
)

/// Extra window height past `screen.maxY` on physical-notch displays.
let notchTopScreenBleedAmount: CGFloat = ExternalDisplayLayout.standardTopScreenBleed

func notchTopScreenBleed(for screenName: String?) -> CGFloat {
    guard let screen = resolvedScreen(named: screenName) else {
        return ExternalDisplayLayout.standardTopScreenBleed
    }
    let mode = ExternalDisplayLayout.renderingMode(
        hasPhysicalNotch: screen.safeAreaInsets.top > 0,
        externalStyle: Defaults[.externalDisplayStyle]
    )
    return ExternalDisplayLayout.topScreenBleed(for: mode)
}

/// Vertical offset from the top screen edge for the Dynamic Island pill.
/// Creates a visual gap so the pill floats below the menu bar, mimicking
/// the iPhone's Dynamic Island detachment from the physical screen edge.
let dynamicIslandTopOffset: CGFloat = ExternalDisplayLayout.dynamicIslandTopOffset

/// Extra horizontal padding applied OUTSIDE the pill clip shape in Dynamic
/// Island mode so the drop shadow has room to render without being clipped
/// by the outer frame constraint.
let dynamicIslandShadowInset: CGFloat = ExternalDisplayLayout.dynamicIslandShadowInset
enum MusicPlayerImageSizes {
    static let cornerRadiusInset: (opened: CGFloat, closed: CGFloat) = (opened: 13.0, closed: 4.0)
    static let size = (opened: CGSize(width: 90, height: 90), closed: CGSize(width: 20, height: 20))
}

func getScreenFrame(_ screen: String? = nil) -> CGRect? {
    var selectedScreen = NSScreen.main

    if let customScreen = screen {
        selectedScreen = NSScreen.screens.first(where: { $0.localizedName == customScreen })
    }
    
    if let screen = selectedScreen {
        return screen.frame
    }
    
    return nil
}

func getClosedNotchSize(screen: String? = nil) -> CGSize {
    guard let selectedScreen = resolvedScreen(named: screen) else {
        // No screen available yet — fall back to the stored defaults.
        return CGSize(width: Defaults[.closedNotchWidth], height: Defaults[.nonNotchHeight])
    }

    let preferences = NotchMetricsPreferences(
        closedNotchWidth: Defaults[.closedNotchWidth],
        notchHeight: Defaults[.notchHeight],
        nonNotchHeight: Defaults[.nonNotchHeight],
        notchHeightMode: Defaults[.notchHeightMode],
        nonNotchHeightMode: Defaults[.nonNotchHeightMode],
        customizePhysicalNotchWidth: Defaults[.customizePhysicalNotchWidth]
    )
    return ExternalDisplayLayout.closedNotchSize(
        profile: DisplayGeometryProfile(screen: selectedScreen),
        preferences: preferences
    )
}
