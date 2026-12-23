import XCTest
@testable import Z_island

final class ExternalDisplayLayoutTests: XCTestCase {
    /// 14" MacBook Pro built-in panel: 1710pt wide, 32pt menu bar, 32pt notch.
    private let builtInNotch = DisplayGeometryProfile(
        frame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
        visibleFrame: CGRect(x: 0, y: 0, width: 1710, height: 1075),
        safeAreaTop: 32,
        auxiliaryTopLeftWidth: 762.5,
        auxiliaryTopRightWidth: 762.5
    )

    /// External monitor starting to the right of the built-in panel, no notch.
    private let externalDisplay = DisplayGeometryProfile(
        frame: CGRect(x: 2560, y: 0, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 2560, y: 0, width: 2560, height: 1415),
        safeAreaTop: 0
    )

    private let preferredNotch = NotchMetricsPreferences(
        closedNotchWidth: 150,
        notchHeight: 42,
        nonNotchHeight: 32,
        notchHeightMode: .matchRealNotchSize,
        nonNotchHeightMode: .matchMenuBar,
        customizePhysicalNotchWidth: false
    )

    func testPhysicalNotchAlwaysUsesStandardNotchEvenWhenDynamicIslandSelected() {
        XCTAssertEqual(
            ExternalDisplayLayout.renderingMode(hasPhysicalNotch: true, externalStyle: .dynamicIsland),
            .standardNotch
        )
        XCTAssertEqual(
            ExternalDisplayLayout.renderingMode(hasPhysicalNotch: true, externalStyle: .notch),
            .standardNotch
        )
    }

    func testNonNotchDisplayHonoursExternalDisplayStylePreference() {
        XCTAssertEqual(
            ExternalDisplayLayout.renderingMode(hasPhysicalNotch: false, externalStyle: .dynamicIsland),
            .dynamicIsland
        )
        XCTAssertEqual(
            ExternalDisplayLayout.renderingMode(hasPhysicalNotch: false, externalStyle: .notch),
            .standardNotch
        )
    }

    func testTopBleedMatchesRenderingMode() {
        XCTAssertEqual(ExternalDisplayLayout.topScreenBleed(for: .standardNotch), 4)
        XCTAssertEqual(ExternalDisplayLayout.topScreenBleed(for: .dynamicIsland), 0)
        XCTAssertEqual(ExternalDisplayLayout.topOffset(for: .standardNotch), 0)
        XCTAssertEqual(ExternalDisplayLayout.topOffset(for: .dynamicIsland), 6)
    }

    func testAdjustedWindowSizeAddsBleedForNotchAndMarginsForIsland() {
        let base = CGSize(width: 640, height: 200)
        XCTAssertEqual(
            ExternalDisplayLayout.adjustedWindowSize(base: base, mode: .standardNotch),
            CGSize(width: 640, height: 204)
        )
        XCTAssertEqual(
            ExternalDisplayLayout.adjustedWindowSize(base: base, mode: .dynamicIsland),
            CGSize(width: 668, height: 206)
        )
    }

    func testClosedNotchSizeUsesAuxiliaryAreasAndRealNotchHeightOnBuiltInScreen() {
        let size = ExternalDisplayLayout.closedNotchSize(profile: builtInNotch, preferences: preferredNotch)
        XCTAssertEqual(size.width, 189, accuracy: 0.001)
        XCTAssertEqual(size.height, 32)
    }

    func testCustomPhysicalNotchWidthOverridesComputedWidth() {
        var prefs = preferredNotch
        prefs.customizePhysicalNotchWidth = true
        prefs.closedNotchWidth = 210

        let size = ExternalDisplayLayout.closedNotchSize(profile: builtInNotch, preferences: prefs)
        XCTAssertEqual(size.width, 210)
        XCTAssertEqual(size.height, 32)
    }

    func testNotchHeightModeMatchMenuBarOnBuiltInScreen() {
        var prefs = preferredNotch
        prefs.notchHeightMode = .matchMenuBar

        let size = ExternalDisplayLayout.closedNotchSize(profile: builtInNotch, preferences: prefs)
        XCTAssertEqual(size.height, 32)
    }

    func testNotchHeightModeCustomOnBuiltInScreen() {
        var prefs = preferredNotch
        prefs.notchHeightMode = .custom
        prefs.notchHeight = 42

        let size = ExternalDisplayLayout.closedNotchSize(profile: builtInNotch, preferences: prefs)
        XCTAssertEqual(size.height, 42)
    }

    func testClosedSizeOnNonNotchDisplayUsesNonNotchHeightMode() {
        let menuBarSized = ExternalDisplayLayout.closedNotchSize(profile: externalDisplay, preferences: preferredNotch)
        XCTAssertEqual(menuBarSized, CGSize(width: 150, height: 25))

        var customPrefs = preferredNotch
        customPrefs.nonNotchHeightMode = .custom
        customPrefs.nonNotchHeight = 36
        let customSized = ExternalDisplayLayout.closedNotchSize(profile: externalDisplay, preferences: customPrefs)
        XCTAssertEqual(customSized, CGSize(width: 150, height: 36))
    }

    func testNonNotchClosedSizeIgnoresPhysicalNotchWidthMode() {
        var prefs = preferredNotch
        prefs.customizePhysicalNotchWidth = true
        prefs.closedNotchWidth = 180
        prefs.notchHeightMode = .custom
        prefs.notchHeight = 44

        let size = ExternalDisplayLayout.closedNotchSize(profile: externalDisplay, preferences: prefs)
        XCTAssertEqual(size, CGSize(width: 180, height: 25))
    }

    func testWindowFrameCentresPanelOnExternalDisplayAndHonoursBleed() {
        let standard = ExternalDisplayLayout.windowFrame(
            windowSize: CGSize(width: 640, height: 222),
            profile: externalDisplay,
            mode: .standardNotch,
            clampToScreen: true
        )
        XCTAssertEqual(standard, CGRect(x: 3520, y: 1222, width: 640, height: 222))

        let island = ExternalDisplayLayout.windowFrame(
            windowSize: CGSize(width: 668, height: 224),
            profile: externalDisplay,
            mode: .dynamicIsland,
            clampToScreen: false
        )
        XCTAssertEqual(island, CGRect(x: 3506, y: 1216, width: 668, height: 224))
    }

    func testWindowFrameClampsOversizedPanelsToDisplayBounds() {
        let frame = ExternalDisplayLayout.windowFrame(
            windowSize: CGSize(width: 4000, height: 2000),
            profile: externalDisplay,
            mode: .standardNotch,
            clampToScreen: true
        )
        XCTAssertEqual(frame, CGRect(x: 2560, y: 0, width: 2560, height: 1444))
    }

    func testClosedHitAreaGrowsOnHoverAndFollowsClearanceOffset() {
        let resting = ExternalDisplayLayout.closedHitArea(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 150, height: 25),
            closedHeight: 25,
            isHovering: false,
            clearanceOffset: 10
        )
        XCTAssertEqual(resting, CGRect(x: 3763, y: 1409, width: 174, height: 31))

        let hovering = ExternalDisplayLayout.closedHitArea(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 150, height: 25),
            closedHeight: 25,
            isHovering: true,
            clearanceOffset: 10
        )
        XCTAssertEqual(hovering, CGRect(x: 3759, y: 1401, width: 182, height: 39))
    }

    func testClosedHitAreaKeepsMinimumWidthForTinyClosedSize() {
        let rect = ExternalDisplayLayout.closedHitArea(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 20, height: 16),
            closedHeight: 16,
            isHovering: false,
            clearanceOffset: 0
        )
        // Minimum 96pt content + 24pt horizontal hover padding.
        XCTAssertEqual(rect.width, 120)
        XCTAssertEqual(rect.height, 22)
        XCTAssertEqual(rect.midX, externalDisplay.frame.midX)
    }

    func testDragOpenRegionUsesCurrentScreenAndPillOffset() {
        let standard = ExternalDisplayLayout.dragOpenRegion(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 150, height: 25),
            mode: .standardNotch,
            clearanceOffset: 0
        )
        XCTAssertEqual(standard, CGRect(x: 3761, y: 1411, width: 158, height: 33))

        let island = ExternalDisplayLayout.dragOpenRegion(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 150, height: 25),
            mode: .dynamicIsland,
            clearanceOffset: 10
        )
        XCTAssertEqual(island, CGRect(x: 3771, y: 1405, width: 158, height: 33))
    }

    func testDragOpenRegionUsesMinimumSizeOnTinyClosedNotch() {
        let rect = ExternalDisplayLayout.dragOpenRegion(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 60, height: 8),
            mode: .standardNotch,
            clearanceOffset: 0
        )
        XCTAssertEqual(rect.width, 128)
        XCTAssertEqual(rect.height, 32)
    }

    func testHiddenHoverActivationStaysAtTopEdgeAndUsesMinimumHeight() {
        let rect = ExternalDisplayLayout.hiddenHoverActivationRect(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 150, height: 32),
            zeroHeightHoverPadding: 10,
            clearanceOffset: 0
        )
        XCTAssertEqual(rect, CGRect(x: 3757, y: 1398, width: 166, height: 42))

        let tiny = ExternalDisplayLayout.hiddenHoverActivationRect(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 100, height: 2),
            zeroHeightHoverPadding: 10,
            clearanceOffset: 0
        )
        XCTAssertEqual(tiny.height, 14)
        XCTAssertEqual(tiny.maxY, externalDisplay.frame.maxY)
    }

    func testHideUntilHoverOnlyAppliesToNonNotchClosedWithoutSneakPeek() {
        XCTAssertTrue(ExternalDisplayLayout.shouldHideUntilHover(
            preferenceEnabled: true,
            hasPhysicalNotch: false,
            isClosed: true,
            isSneakPeekVisible: false
        ))
        XCTAssertFalse(ExternalDisplayLayout.shouldHideUntilHover(
            preferenceEnabled: false,
            hasPhysicalNotch: false,
            isClosed: true,
            isSneakPeekVisible: false
        ))
        XCTAssertFalse(ExternalDisplayLayout.shouldHideUntilHover(
            preferenceEnabled: true,
            hasPhysicalNotch: true,
            isClosed: true,
            isSneakPeekVisible: false
        ))
        XCTAssertFalse(ExternalDisplayLayout.shouldHideUntilHover(
            preferenceEnabled: true,
            hasPhysicalNotch: false,
            isClosed: false,
            isSneakPeekVisible: false
        ))
        XCTAssertFalse(ExternalDisplayLayout.shouldHideUntilHover(
            preferenceEnabled: true,
            hasPhysicalNotch: false,
            isClosed: true,
            isSneakPeekVisible: true
        ))
    }
}
