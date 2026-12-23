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

/// Pure decision rules for hover-driven auto-close of the notch panel.
///
/// While the panel is open SwiftUI can emit `.onHover(false)` spuriously when
/// the view under the pointer re-renders (typing in the clipboard search field
/// adds the clear button and rebuilds the result grid) or when the non-activating
/// panel becomes key. Trusting that callback closed the panel mid-typing.
/// A hover exit only counts once the pointer has actually left the open window.
enum NotchHoverExitPolicy {
    static func shouldIgnoreHoverExit(
        notchState: NotchState,
        pointerInsideNotchWindow: Bool
    ) -> Bool {
        notchState == .open && pointerInsideNotchWindow
    }
}
