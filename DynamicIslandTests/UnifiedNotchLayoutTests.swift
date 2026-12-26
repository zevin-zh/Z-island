import CoreGraphics
import XCTest
@testable import Z_island

final class UnifiedNotchLayoutTests: XCTestCase {
    func testUnifiedOpenSizeIs540By184OnStandardDisplays() {
        for screenWidth in [1280, 1440, 1710, 1920, 2560] as [CGFloat] {
            let size = unifiedOpenNotchSize(screenWidth: screenWidth)
            XCTAssertEqual(size, CGSize(width: 540, height: 184))
        }
    }

    func testUnifiedOpenSizeFallsBackTo540By184WithoutScreenWidth() {
        XCTAssertEqual(unifiedOpenNotchSize(screenWidth: nil), CGSize(width: 540, height: 184))
        XCTAssertEqual(unifiedOpenNotchSize(screenWidth: 0), CGSize(width: 540, height: 184))
    }

    func testNarrowScreensClampWidthWith420Floor() {
        // 560 - 60 = 500, inside [420, 540].
        XCTAssertEqual(unifiedOpenNotchSize(screenWidth: 560), CGSize(width: 500, height: 184))
        // 480 - 60 = 420, exact floor.
        XCTAssertEqual(unifiedOpenNotchSize(screenWidth: 480), CGSize(width: 420, height: 184))
        // 450 - 60 = 390 -> clamped up to 420 floor.
        XCTAssertEqual(unifiedOpenNotchSize(screenWidth: 450), CGSize(width: 420, height: 184))
    }

    func testOpenNotchSizeIgnoresLegacyStoredWidthDefault() {
        let defaults = UserDefaults.standard
        defaults.set(690, forKey: "openNotchWidth")
        defer {
            defaults.removeObject(forKey: "openNotchWidth")
        }

        let size = openNotchSize
        XCTAssertEqual(size.height, 184)
        XCTAssertEqual(size, unifiedOpenNotchSize(screenWidth: NSScreen.main?.frame.width))
        if (NSScreen.main?.frame.width ?? 0) >= 600 {
            XCTAssertEqual(size.width, 540)
        }
    }

    func testUnifiedCornerInsetsShadowPaddingAndIslandWindowAdjustment() {
        XCTAssertEqual(cornerRadiusInsets.opened.top, 20)
        XCTAssertEqual(cornerRadiusInsets.opened.bottom, 24)
        XCTAssertEqual(cornerRadiusInsets.closed.top, 6)
        XCTAssertEqual(cornerRadiusInsets.closed.bottom, 14)
        XCTAssertEqual(notchShadowPadding, 16)

        let padded = addShadowPadding(to: CGSize(width: 540, height: 184))
        XCTAssertEqual(padded, CGSize(width: 540, height: 200))

        // Dynamic Island mode adds 14pt horizontal shadow insets each side and
        // the 6pt floating top offset — the same unified 540x184 content size.
        let islandWindow = ExternalDisplayLayout.adjustedWindowSize(
            base: padded,
            mode: .dynamicIsland
        )
        XCTAssertEqual(islandWindow, CGSize(width: 568, height: 206))

        let notchWindow = ExternalDisplayLayout.adjustedWindowSize(
            base: padded,
            mode: .standardNotch
        )
        XCTAssertEqual(notchWindow, CGSize(width: 540, height: 204))
    }
}
