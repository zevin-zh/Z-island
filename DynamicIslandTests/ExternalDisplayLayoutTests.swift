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

    func testClosedHitAreaIsTightAndFollowsClearanceOffset() {
        let rect = ExternalDisplayLayout.closedHitArea(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 150, height: 25),
            closedHeight: 25,
            clearanceOffset: 10
        )
        // Visible island: x 3775...3925, y 1415...1440. Hit area adds 1pt per side.
        XCTAssertEqual(rect, CGRect(x: 3774, y: 1414, width: 152, height: 27))
        XCTAssertTrue(rect.contains(CGRect(x: 3775, y: 1415, width: 150, height: 24)))
    }

    func testClosedHitAreaStaysTightForTinyClosedSize() {
        let rect = ExternalDisplayLayout.closedHitArea(
            profile: externalDisplay,
            closedNotchSize: CGSize(width: 20, height: 16),
            closedHeight: 16,
            clearanceOffset: 0
        )
        XCTAssertEqual(rect.width, 22)
        XCTAssertEqual(rect.height, 18)
        XCTAssertEqual(rect.midX, externalDisplay.frame.midX)
    }

    func testClosedHitAreaExcludesPointerSixToTenPointsOutside() {
        let size = CGSize(width: 150, height: 25)
        for profile in [externalDisplay, builtInNotch] {
            let mode: DisplayIslandRenderingMode = .standardNotch
            let topOffset = ExternalDisplayLayout.topOffset(for: mode)
            let rect = ExternalDisplayLayout.closedHitArea(
                profile: profile,
                closedNotchSize: size,
                closedHeight: size.height,
                mode: mode,
                clearanceOffset: 0
            )
            let visibleMinX = profile.frame.midX - size.width / 2
            let visibleMaxX = profile.frame.midX + size.width / 2
            let visibleMinY = profile.frame.maxY - topOffset - size.height
            let midY = visibleMinY + size.height / 2

            for distance in [CGFloat(6), CGFloat(8), CGFloat(10)] {
                XCTAssertFalse(rect.contains(CGPoint(x: visibleMinX - distance, y: midY)))
                XCTAssertFalse(rect.contains(CGPoint(x: visibleMaxX + distance, y: midY)))
                XCTAssertFalse(rect.contains(CGPoint(x: profile.frame.midX, y: visibleMinY - distance)))
            }
        }
    }

    func testClosedHitAreaContainsVisibleCenterAndNearEdges() {
        let size = CGSize(width: 150, height: 25)
        let rect = ExternalDisplayLayout.closedHitArea(
            profile: builtInNotch,
            closedNotchSize: size,
            closedHeight: size.height,
            mode: .standardNotch,
            clearanceOffset: 0
        )
        let midX = builtInNotch.frame.midX
        let top = builtInNotch.frame.maxY
        let bottom = top - size.height

        XCTAssertTrue(rect.contains(CGPoint(x: midX, y: bottom + size.height / 2)))
        XCTAssertTrue(rect.contains(CGPoint(x: midX - size.width / 2 + 0.5, y: bottom + size.height / 2)))
        XCTAssertTrue(rect.contains(CGPoint(x: midX + size.width / 2 - 0.5, y: bottom + size.height / 2)))
        XCTAssertTrue(rect.contains(CGPoint(x: midX, y: bottom + 0.5)))
        XCTAssertTrue(rect.contains(CGPoint(x: midX, y: top - 0.5)))
    }

    func testClosedHitAreaAlignsDynamicIslandTopOffset() {
        let size = CGSize(width: 150, height: 25)
        let rect = ExternalDisplayLayout.closedHitArea(
            profile: externalDisplay,
            closedNotchSize: size,
            closedHeight: size.height,
            mode: .dynamicIsland,
            clearanceOffset: 10
        )
        // Visible pill spans y 1409...1434 (6pt below screen top 1440); hit rect adds 1pt.
        XCTAssertEqual(rect, CGRect(x: 3774, y: 1408, width: 152, height: 27))

        let midX = rect.midX
        XCTAssertTrue(rect.contains(CGPoint(x: midX, y: 1421.5)))
        XCTAssertTrue(rect.contains(CGPoint(x: midX - 74.5, y: 1409.5)))
        XCTAssertTrue(rect.contains(CGPoint(x: midX + 74.5, y: 1433.5)))
        // Points inside the 6pt top gap (outside the pill) or below the pill do not trigger.
        XCTAssertFalse(rect.contains(CGPoint(x: midX, y: 1437)))
        XCTAssertFalse(rect.contains(CGPoint(x: midX, y: 1440)))
        for distance in [CGFloat(6), CGFloat(8), CGFloat(10)] {
            XCTAssertFalse(rect.contains(CGPoint(x: midX, y: 1409 - distance)))
        }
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
