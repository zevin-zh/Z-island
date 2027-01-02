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
import XCTest
@testable import Z_island
final class MediaKeyLockPolicyTests: XCTestCase {
    private let brightnessOn = MediaKeyConfiguration(
        interceptBrightness: true,
        interceptCommandModifiedBrightness: false
    )

    func testInterceptsBrightnessWhenUnlocked() {
        XCTAssertTrue(
            MediaKeyInterceptor.interceptsBrightness(
                isLocked: false,
                configuration: brightnessOn,
                modifiers: []
            )
        )
    }

    func testPassesBrightnessThroughWhenLocked() {
        XCTAssertFalse(
            MediaKeyInterceptor.interceptsBrightness(
                isLocked: true,
                configuration: brightnessOn,
                modifiers: []
            )
        )
    }

    func testCommandBrightnessInterceptsBacklightOnlyWithCommand() {
        let backlightOn = MediaKeyConfiguration(
            interceptBrightness: false,
            interceptCommandModifiedBrightness: true
        )
        XCTAssertTrue(
            MediaKeyInterceptor.interceptsBrightness(
                isLocked: false,
                configuration: backlightOn,
                modifiers: [.command]
            )
        )
        XCTAssertFalse(
            MediaKeyInterceptor.interceptsBrightness(
                isLocked: false,
                configuration: backlightOn,
                modifiers: []
            )
        )
    }
}
