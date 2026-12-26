import AppKit
import XCTest
@testable import Z_island

final class HapticFeedbackTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)

    private func evaluate(
        policy: inout HoverHapticTriggerPolicy,
        inside: Bool,
        closed: Bool = true,
        fileDrag: Bool = false,
        locked: Bool = false,
        enabled: Bool = true,
        offset: TimeInterval = 0
    ) -> Bool {
        policy.evaluate(
            pointerInsideRegion: inside,
            isIslandClosed: closed,
            isFileDragActive: fileDrag,
            isScreenLocked: locked,
            isEnabled: enabled,
            at: start.addingTimeInterval(offset)
        )
    }

    func testFirstEntryFiresImmediatelyAndOnlyOnceWhileInside() {
        var policy = HoverHapticTriggerPolicy()
        XCTAssertTrue(evaluate(policy: &policy, inside: true, offset: 0.05))
        XCTAssertFalse(evaluate(policy: &policy, inside: true, offset: 0.2))
        XCTAssertFalse(evaluate(policy: &policy, inside: true, offset: 2))
    }

    func testExitAndReentryAfterCooldownFiresAgain() {
        var policy = HoverHapticTriggerPolicy()
        XCTAssertTrue(evaluate(policy: &policy, inside: true, offset: 0))
        XCTAssertFalse(evaluate(policy: &policy, inside: false, offset: 0.1))
        XCTAssertTrue(evaluate(policy: &policy, inside: true, offset: 0.41))
    }

    func testReentryInsideCooldownIsSuppressedAndConsumed() {
        var policy = HoverHapticTriggerPolicy()
        XCTAssertTrue(evaluate(policy: &policy, inside: true, offset: 0))
        XCTAssertFalse(evaluate(policy: &policy, inside: false, offset: 0.05))
        XCTAssertFalse(evaluate(policy: &policy, inside: true, offset: 0.1))
        XCTAssertFalse(evaluate(policy: &policy, inside: true, offset: 0.5))
    }

    func testOpenPanelSuppressesEntryAndClosingUnderStationaryPointerDoesNotBuzz() {
        var policy = HoverHapticTriggerPolicy()
        XCTAssertFalse(evaluate(policy: &policy, inside: true, closed: false, offset: 0))
        XCTAssertFalse(evaluate(policy: &policy, inside: true, closed: true, offset: 1))
        XCTAssertFalse(evaluate(policy: &policy, inside: false, closed: true, offset: 1.1))
        XCTAssertTrue(evaluate(policy: &policy, inside: true, closed: true, offset: 1.2))
    }

    func testFileDragLockScreenAndDisabledSettingSuppressWithoutPendingTrigger() {
        for gate in ["fileDrag", "locked", "disabled"] {
            var policy = HoverHapticTriggerPolicy()
            let suppressed = evaluate(
                policy: &policy,
                inside: true,
                fileDrag: gate == "fileDrag",
                locked: gate == "locked",
                enabled: gate != "disabled",
                offset: 0
            )
            XCTAssertFalse(suppressed, gate)
            XCTAssertFalse(evaluate(policy: &policy, inside: true, offset: 1), gate)
        }
    }

    func testServiceUsesNativePatternNowAndSharesRateLimitAcrossCallers() {
        var performed: [(NSHapticFeedbackManager.FeedbackPattern, NSHapticFeedbackManager.PerformanceTime)] = []
        let service = HapticFeedbackService { pattern, time in
            performed.append((pattern, time))
        }

        // Simulates click/gesture followed immediately by hover, then a later tap.
        XCTAssertTrue(service.perform(at: start))
        XCTAssertFalse(service.perform(at: start.addingTimeInterval(0.2)))
        XCTAssertFalse(service.perform(at: start.addingTimeInterval(0.39)))
        XCTAssertTrue(service.perform(at: start.addingTimeInterval(0.41)))

        XCTAssertEqual(performed.count, 2)
        XCTAssertEqual(performed.first?.0, .alignment)
        XCTAssertEqual(performed.first?.1, .now)
    }
}
