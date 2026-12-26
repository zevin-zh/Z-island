import CoreGraphics
import XCTest
@testable import Z_island

final class HoverPreviewTests: XCTestCase {
    private let closed = CGSize(width: 200, height: 32)

    func testEnterStartsPreviewImmediatelyWithExpectedSizeAndHalfSecondDeadline() {
        var policy = HoverPreviewPolicy()
        let schedule = policy.beginHover(
            at: 0,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )

        XCTAssertEqual(schedule.delay, 0.5, accuracy: 1e-9)
        // 200 * 0.28 = 56 -> clamped to min 56pt growth; +8pt height.
        XCTAssertEqual(schedule.previewSize, CGSize(width: 256, height: 40))
        XCTAssertTrue(policy.isArmed)
        XCTAssertEqual(schedule.token, policy.generation)
    }

    func testWidthGrowthClampsToRangeAndCapsAtBudget() {
        // 120 * 0.28 = 33.6 -> min 56 growth.
        XCTAssertEqual(
            HoverPreviewPolicy.previewTargetSize(closedSize: CGSize(width: 120, height: 32)),
            CGSize(width: 176, height: 40)
        )
        // 300 * 0.28 = 84 -> max 80 growth.
        XCTAssertEqual(
            HoverPreviewPolicy.previewTargetSize(closedSize: CGSize(width: 300, height: 32)),
            CGSize(width: 380, height: 40)
        )
        // Budget smaller than desired width clamps down, but never below closed width.
        XCTAssertEqual(
            HoverPreviewPolicy.previewTargetSize(closedSize: closed, maximumWidth: 240),
            CGSize(width: 240, height: 40)
        )
        XCTAssertEqual(
            HoverPreviewPolicy.previewTargetSize(closedSize: closed, maximumWidth: 150),
            CGSize(width: 200, height: 40)
        )
    }

    func testStayingInsideForHalfSecondOpensExactlyOnce() {
        var policy = HoverPreviewPolicy()
        let schedule = policy.beginHover(
            at: 10,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )

        XCTAssertFalse(shouldOpen(&policy, at: 10.3, token: schedule.token))
        XCTAssertFalse(shouldOpen(&policy, at: 10.49, token: schedule.token))
        XCTAssertTrue(shouldOpen(&policy, at: 10.5, token: schedule.token))
        XCTAssertFalse(shouldOpen(&policy, at: 10.8, token: schedule.token), "Open must be one-shot")
        XCTAssertFalse(policy.isArmed)
    }

    func testExitBeforeHalfSecondRevertsAndBlocksLateOpen() {
        var policy = HoverPreviewPolicy()
        let schedule = policy.beginHover(
            at: 0,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )

        XCTAssertNil(policy.cancel())
        XCTAssertFalse(policy.isArmed)
        XCTAssertFalse(shouldOpen(&policy, at: 0.5, token: schedule.token))
        XCTAssertFalse(shouldOpen(&policy, at: 5, token: schedule.token))

        // Re-entry gets a fresh token; the old task still cannot fire.
        let next = policy.beginHover(
            at: 1,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )
        XCTAssertNotEqual(next.token, schedule.token)
        XCTAssertFalse(shouldOpen(&policy, at: 1.6, token: schedule.token))
        XCTAssertTrue(shouldOpen(&policy, at: 1.6, token: next.token))
    }

    func testDuplicateHoverCallbacksDoNotRestartHalfSecondClock() {
        var policy = HoverPreviewPolicy()
        let first = policy.beginHover(
            at: 0,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )
        let second = policy.beginHover(
            at: 0.35,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )

        XCTAssertEqual(first.token, second.token)
        XCTAssertEqual(second.delay, 0.15, accuracy: 1e-9)
        XCTAssertTrue(shouldOpen(&policy, at: 0.5, token: first.token))
    }

    func testMinimumHoverDurationAboveHalfSecondIsRespectedFromEntry() {
        var policy = HoverPreviewPolicy()
        let schedule = policy.beginHover(
            at: 0,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.8,
            reducedMotion: false
        )
        XCTAssertEqual(schedule.delay, 0.8, accuracy: 1e-9)
        XCTAssertFalse(shouldOpen(&policy, at: 0.5, token: schedule.token))
        XCTAssertFalse(shouldOpen(&policy, at: 0.79, token: schedule.token))
        XCTAssertTrue(shouldOpen(&policy, at: 0.8, token: schedule.token))
    }

    func testToggleDisabledFallsBackToLegacyDelayWithNoPreview() {
        var policy = HoverPreviewPolicy()
        let defaultSchedule = policy.beginHover(
            at: 0,
            closedSize: closed,
            previewEnabled: false,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )
        XCTAssertNil(defaultSchedule.previewSize)
        XCTAssertEqual(defaultSchedule.delay, 0.3, accuracy: 1e-9)
        XCTAssertFalse(shouldOpen(&policy, at: 0.2, token: defaultSchedule.token))
        XCTAssertTrue(shouldOpen(&policy, at: 0.3, token: defaultSchedule.token))

        policy.cancel()
        let customSchedule = policy.beginHover(
            at: 1,
            closedSize: closed,
            previewEnabled: false,
            minimumHoverDuration: 0.75,
            reducedMotion: false
        )
        XCTAssertNil(customSchedule.previewSize)
        XCTAssertEqual(customSchedule.delay, 0.75, accuracy: 1e-9)
    }

    func testReducedMotionSkipsVisualStretchButKeepsHalfSecondWait() {
        var policy = HoverPreviewPolicy()
        let schedule = policy.beginHover(
            at: 0,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: true
        )
        XCTAssertNil(schedule.previewSize)
        XCTAssertEqual(schedule.delay, 0.5, accuracy: 1e-9)
        XCTAssertFalse(shouldOpen(&policy, at: 0.3, token: schedule.token))
        XCTAssertTrue(shouldOpen(&policy, at: 0.5, token: schedule.token))
    }

    func testShouldOpenRequiresPointerInsideAndOpenConditions() {
        var policy = HoverPreviewPolicy()
        let schedule = policy.beginHover(
            at: 0,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )

        XCTAssertFalse(policy.shouldOpen(
            at: 0.5, token: schedule.token, pointerInsideHoverArea: false, canOpen: true
        ))
        // Lock screen / file drag / hover suppression blocks open even while timer is live.
        XCTAssertFalse(policy.shouldOpen(
            at: 0.5, token: schedule.token, pointerInsideHoverArea: true, canOpen: false
        ))
    }

    func testResetAfterManualOpenOrCloseInvalidatesPendingToken() {
        var policy = HoverPreviewPolicy()
        let schedule = policy.beginHover(
            at: 0,
            closedSize: closed,
            previewEnabled: true,
            minimumHoverDuration: 0.3,
            reducedMotion: false
        )
        policy.cancel() // manual click open / vm.close / settings change
        XCTAssertFalse(shouldOpen(&policy, at: 0.6, token: schedule.token))
    }

    private func shouldOpen(
        _ policy: inout HoverPreviewPolicy,
        at time: TimeInterval,
        token: UInt64
    ) -> Bool {
        policy.shouldOpen(
            at: time,
            token: token,
            pointerInsideHoverArea: true,
            canOpen: true
        )
    }


    // MARK: - Continuous container geometry (top anchored, no nil handoff)

    func testPreviewAndOpenFrameSizesKeepTopAnchoredAndGrowDownward() {
        let closedHPadding: CGFloat = 14
        let closedInner = CGSize(width: 220, height: 25) // closedW ~200 + face/padding
        let previewTarget = HoverPreviewPolicy.previewTargetSize(closedSize: closed)
        let previewInner = HoverPreviewContainerGeometry.previewInnerSize(
            previewSize: previewTarget,
            closedHorizontalPadding: closedHPadding
        )

        let closedOuter = HoverPreviewContainerGeometry.topAnchoredOuterRect(
            innerSize: closedInner,
            horizontalPadding: closedHPadding
        )
        let previewOuter = HoverPreviewContainerGeometry.topAnchoredOuterRect(
            innerSize: previewInner,
            horizontalPadding: closedHPadding
        )

        XCTAssertEqual(previewOuter.minY, closedOuter.minY, accuracy: 1e-9, "Top edge must never drift")
        XCTAssertEqual(previewOuter.midX, closedOuter.midX, accuracy: 1e-9)
        XCTAssertGreaterThan(previewOuter.height, closedOuter.height)
        XCTAssertGreaterThan(previewOuter.width, closedOuter.width)
        XCTAssertGreaterThan(previewOuter.maxY, closedOuter.maxY, "Growth extends downward")

        // Revert before 0.5s returns to the exact closed rect.
        let revertedOuter = HoverPreviewContainerGeometry.topAnchoredOuterRect(
            innerSize: closedInner,
            horizontalPadding: closedHPadding
        )
        XCTAssertEqual(revertedOuter, closedOuter)

        // Open target matches the full-open outer black geometry (openSize + 24h / +12v).
        let openSize = CGSize(width: 640, height: 200)
        let openHPadding: CGFloat = 14
        let openInner = HoverPreviewContainerGeometry.openInnerSize(
            openSize: openSize,
            openHorizontalPadding: openHPadding
        )
        let openOuter = HoverPreviewContainerGeometry.topAnchoredOuterRect(
            innerSize: openInner,
            horizontalPadding: openHPadding,
            extraHorizontalPadding: 12,
            bottomPadding: 12
        )
        XCTAssertEqual(openOuter.width, openSize.width + 24, accuracy: 1e-9)
        XCTAssertEqual(openOuter.height, openSize.height + 12, accuracy: 1e-9)
        XCTAssertEqual(openOuter.minY, closedOuter.minY, accuracy: 1e-9)
        XCTAssertGreaterThan(openOuter.width, previewOuter.width)
        XCTAssertGreaterThan(openOuter.height, previewOuter.height)
    }

    func testTopBleedOverlayStaysStrictlyAboveNotchWithoutOverlap() {
        for bleed in [CGFloat(0), 2.5, 4] {
            let stripHeight = HoverPreviewContainerGeometry.topBleedOverlayHeight(bleed: bleed)
            // Strip sits at top of window: y in [0, stripHeight]. Notch black body
            // starts at y = bleed (after `.padding(.top, bleed)`).
            let stripMaxY = stripHeight
            let bodyMinY = bleed
            XCTAssertEqual(stripMaxY, bodyMinY, accuracy: 1e-9, "Strip must touch body with zero seam")
            XCTAssertLessThanOrEqual(stripMaxY, bodyMinY + 1e-9, "Square strip must never paint over concave top corners")
        }
        XCTAssertEqual(HoverPreviewContainerGeometry.topBleedOverlayHeight(bleed: 4), 4, accuracy: 1e-9)
        XCTAssertEqual(HoverPreviewContainerGeometry.topBleedOverlayHeight(bleed: 0), 0)
    }

    func testClosedOuterMatchesBaselineNaturalBodyPlusClosedPadding() {
        // Baseline b16ff6d0 closed body: NotchLayout() natural size (closedW - 20 by closedH)
        // + 14pt horizontal padding (closed.bottom radius), 0 bottom padding.
        let closedNotchSize = CGSize(width: 200, height: 32)
        let closedInner = CGSize(width: closedNotchSize.width - 20, height: closedNotchSize.height)
        let closedOuter = HoverPreviewContainerGeometry.outerBlackSize(
            innerSize: closedInner,
            horizontalPadding: 14
        )
        XCTAssertEqual(closedOuter.width, 208, accuracy: 1e-9)
        XCTAssertEqual(closedOuter.height, 32, accuracy: 1e-9)
        let rect = HoverPreviewContainerGeometry.topAnchoredOuterRect(
            innerSize: closedInner,
            horizontalPadding: 14
        )
        XCTAssertEqual(rect.minY, 0, accuracy: 1e-9, "Black body starts right below the 4pt bleed strip (window y = bleed)")
        XCTAssertEqual(rect.height, closedOuter.height, accuracy: 1e-9)
    }

    func testPreviewHitRectStaysTopFlushWithClosedIslandAndCoversWings() {
        // Cocoa coordinates: larger y is higher on screen.
        let closedRect = CGRect(x: 100, y: 1000, width: 200, height: 32)
        let previewSize = CGSize(width: 264, height: 40)
        let hitRect = HoverPreviewContainerGeometry.previewHitRect(
            closedRect: closedRect,
            previewSize: previewSize
        )
        XCTAssertEqual(hitRect.maxY, closedRect.maxY, accuracy: 1e-9, "Top edge anchored to closed top")
        XCTAssertLessThan(hitRect.minY, closedRect.minY, "Bottom extends below closed bottom")
        XCTAssertLessThan(hitRect.minX, closedRect.minX)
        XCTAssertGreaterThan(hitRect.maxX, closedRect.maxX)
        XCTAssertEqual(hitRect.midX, closedRect.midX, accuracy: 1e-9)
    }
}

