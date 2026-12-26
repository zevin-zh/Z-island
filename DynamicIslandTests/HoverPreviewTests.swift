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
}
