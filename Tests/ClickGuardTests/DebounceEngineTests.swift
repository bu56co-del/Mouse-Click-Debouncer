//  DebounceEngineTests.swift
//  ClickGuardTests
//
//  The tests that matter most (SPEC §2: the engine is the one part fully
//  verifiable without a physical mouse). Covers the cases required by
//  SPEC §4 Phase 2 — single click, chatter, genuine double-click, drag,
//  interleaved buttons, exact threshold boundary — plus the edge cases
//  around state updates that are easy to get wrong.

import XCTest
@testable import ClickGuardCore

final class DebounceEngineTests: XCTestCase {

    /// 50 ms in nanoseconds — the default threshold.
    private let threshold: UInt64 = 50_000_000

    /// Milliseconds → nanoseconds, to keep the test timelines readable.
    private func ms(_ value: UInt64) -> UInt64 { value * 1_000_000 }

    private func makeEngine(
        buttons: Set<DebouncedButton> = Set(DebouncedButton.allCases)
    ) -> DebounceEngine {
        DebounceEngine(thresholdNanos: threshold, debouncedButtons: buttons)
    }

    // MARK: - SPEC Phase 2 required cases

    func testNormalSingleClickPasses() {
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1080)), .pass)
        XCTAssertEqual(engine.suppressedPairCount, 0)
    }

    func testChatterPairIsSuppressed() {
        // The chatter signature from SPEC §3.3: down · up · [10 ms] · down · up.
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        // 10 ms after the up: chatter down — suppressed, with the gap reported.
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1110)),
            .suppress(.chatterDown(gapNanos: ms(10)))
        )
        // Its matching up MUST also be suppressed (§3.3: suppress the PAIR).
        XCTAssertEqual(
            engine.decide(button: 0, isDown: false, timestampNanos: ms(1160)),
            .suppress(.pairedUp)
        )
        XCTAssertEqual(engine.suppressedPairCount, 1)
    }

    func testGenuineDoubleClickAt200msPasses() {
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1090)), .pass)
        // Second click 200 ms after the up — a fast but human double-click.
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1290)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1370)), .pass)
        XCTAssertEqual(engine.suppressedPairCount, 0)
    }

    func testDragPasses() {
        // Down, long hold (2 s of dragging), up — then another click.
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(3000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(3400)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(3480)), .pass)
        XCTAssertEqual(engine.suppressedPairCount, 0)
    }

    func testInterleavedButtonsAreIndependent() {
        var engine = makeEngine()
        // Left clicks and releases at t=1000..1100.
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        // A right-button DOWN 5 ms after the LEFT up must pass — the gap that
        // matters is per button, not global.
        XCTAssertEqual(engine.decide(button: 1, isDown: true, timestampNanos: ms(1105)), .pass)
        // Left chatter in the middle of the right press is still caught…
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1110)),
            .suppress(.chatterDown(gapNanos: ms(10)))
        )
        XCTAssertEqual(
            engine.decide(button: 0, isDown: false, timestampNanos: ms(1150)),
            .suppress(.pairedUp)
        )
        // …and the right button's own up is untouched by left's suppression.
        XCTAssertEqual(engine.decide(button: 1, isDown: false, timestampNanos: ms(1200)), .pass)
        XCTAssertEqual(engine.suppressedPairCount, 1)
    }

    func testGapExactlyAtThresholdPasses() {
        // §3.3 uses a strict `<`: a gap of exactly the threshold is NOT
        // chatter. With threshold 50 ms: gap 50.000000 ms passes…
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1100) + threshold),
            .pass
        )
    }

    func testGapJustUnderThresholdIsSuppressed() {
        // …while one nanosecond less is.
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1100) + threshold - 1),
            .suppress(.chatterDown(gapNanos: threshold - 1))
        )
    }

    // MARK: - Button configuration

    func testNotConfiguredButtonIsNeverSuppressed() {
        // Engine debounces LEFT only; a chattering right button passes
        // through untouched.
        var engine = makeEngine(buttons: [.left])
        XCTAssertEqual(engine.decide(button: 1, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 1, isDown: false, timestampNanos: ms(1100)), .pass)
        XCTAssertEqual(engine.decide(button: 1, isDown: true, timestampNanos: ms(1110)), .pass)
        XCTAssertEqual(engine.decide(button: 1, isDown: false, timestampNanos: ms(1160)), .pass)
        XCTAssertEqual(engine.suppressedPairCount, 0)
    }

    func testOtherGroupCoversAllHigherButtonIndices() {
        // "other" = middle (2) and every extra button (3+). Each keeps its
        // own independent state.
        var engine = makeEngine(buttons: [.other])
        for button in [2, 7] {
            XCTAssertEqual(engine.decide(button: button, isDown: true, timestampNanos: ms(1000)), .pass)
            XCTAssertEqual(engine.decide(button: button, isDown: false, timestampNanos: ms(1100)), .pass)
            XCTAssertEqual(
                engine.decide(button: button, isDown: true, timestampNanos: ms(1112)),
                .suppress(.chatterDown(gapNanos: ms(12))),
                "button \(button) should be debounced as part of the 'other' group"
            )
            XCTAssertEqual(
                engine.decide(button: button, isDown: false, timestampNanos: ms(1150)),
                .suppress(.pairedUp)
            )
        }
        // And left is untouched under this configuration.
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1010)), .pass)
        XCTAssertEqual(engine.suppressedPairCount, 2)
    }

    func testButtonGroupMapping() {
        XCTAssertEqual(DebounceEngine.group(forButtonIndex: 0), .left)
        XCTAssertEqual(DebounceEngine.group(forButtonIndex: 1), .right)
        XCTAssertEqual(DebounceEngine.group(forButtonIndex: 2), .other)
        XCTAssertEqual(DebounceEngine.group(forButtonIndex: 31), .other)
    }

    func testOutOfRangeButtonPasses() {
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 32, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: -1, isDown: true, timestampNanos: ms(1000)), .pass)
    }

    // MARK: - State-update edge cases

    func testUpWithoutPriorDownPasses() {
        // ClickGuard started while the button was already held: the first
        // event we see is an up. It must pass (and become the reference up).
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1010)),
            .suppress(.chatterDown(gapNanos: ms(10))),
            "the passed up must have become the chatter reference point"
        )
    }

    func testSecondBounceWithinThresholdAlsoSuppressed() {
        // Two bounces after one real click, all within the threshold of the
        // real up: both must be caught. (Suppressed ups do NOT move the
        // reference point — that is what makes this work.)
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        // Bounce 1 at +5 ms.
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1105)),
            .suppress(.chatterDown(gapNanos: ms(5)))
        )
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1115)), .suppress(.pairedUp))
        // Bounce 2 at +30 ms from the REAL up (not from the suppressed one).
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1130)),
            .suppress(.chatterDown(gapNanos: ms(30)))
        )
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1140)), .suppress(.pairedUp))
        XCTAssertEqual(engine.suppressedPairCount, 2)
    }

    func testLateUpAfterSuppressedDownPassesAsRealRelease() {
        // Press-side bounce followed by a HOLD (seen in the Phase 1 data:
        // suppressed downs whose ups came 449-1441 ms later): the up
        // arriving far beyond the pairing window is the user's real release.
        // It must pass — and become the new reference up.
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1005)), .pass)
        // Bounce re-down 7 ms after the micro-up: suppressed, trap armed.
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1012)),
            .suppress(.chatterDown(gapNanos: ms(7)))
        )
        // The user holds/drags; the release comes 1.5 s later — way past the
        // 50 ms pairing window. It passes.
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(2512)), .pass)
        // …and it IS the new reference: a bounce 20 ms after it is caught.
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(2532)),
            .suppress(.chatterDown(gapNanos: ms(20)))
        )
    }

    func testUpExactlyAtPairWindowBoundaryIsSuppressed() {
        // The pairing window is inclusive: an up exactly `threshold` after
        // the suppressed down still counts as the bounce's own cycle.
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1110)),
            .suppress(.chatterDown(gapNanos: ms(10)))
        )
        XCTAssertEqual(
            engine.decide(button: 0, isDown: false, timestampNanos: ms(1110) + threshold),
            .suppress(.pairedUp)
        )
        // One nanosecond later would have passed:
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1500)),
            .pass,
            "sanity: engine still working after the boundary case"
        )
    }

    func testSuppressedUpDoesNotBecomeTheReferenceUp() {
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        // Suppressed pair at +10/+20 ms.
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1110)),
            .suppress(.chatterDown(gapNanos: ms(10)))
        )
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1120)), .suppress(.pairedUp))
        // A down at +65 ms from the real up (but only +45 ms from the
        // suppressed up) must PASS — proving the reference is still the real
        // up at t=1100, not the suppressed up at t=1120.
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1165)), .pass)
    }

    func testNormalClickAfterChatterPasses() {
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1110)),
            .suppress(.chatterDown(gapNanos: ms(10)))
        )
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1160)), .suppress(.pairedUp))
        // 300 ms later: a real click, fully passed — the suppress-next-up
        // flag must not leak onto it.
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1460)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1540)), .pass)
        XCTAssertEqual(engine.suppressedPairCount, 1)
    }

    func testThresholdIsMutableAtRuntime() {
        // The menu-bar app changes the threshold live (phase 4).
        var engine = makeEngine()
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1000)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1100)), .pass)
        engine.thresholdNanos = ms(20)
        // A 30 ms gap: chatter under the old 50 ms threshold, fine under 20.
        XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: ms(1130)), .pass)
        XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: ms(1210)), .pass)
        engine.thresholdNanos = ms(50)
        XCTAssertEqual(
            engine.decide(button: 0, isDown: true, timestampNanos: ms(1240)),
            .suppress(.chatterDown(gapNanos: ms(30)))
        )
    }

    func testSuppressedPairCountAccumulates() {
        var engine = makeEngine()
        var t: UInt64 = ms(1000)
        for _ in 0..<3 {
            XCTAssertEqual(engine.decide(button: 0, isDown: true, timestampNanos: t), .pass)
            XCTAssertEqual(engine.decide(button: 0, isDown: false, timestampNanos: t + ms(100)), .pass)
            XCTAssertEqual(
                engine.decide(button: 0, isDown: true, timestampNanos: t + ms(110)),
                .suppress(.chatterDown(gapNanos: ms(10)))
            )
            XCTAssertEqual(
                engine.decide(button: 0, isDown: false, timestampNanos: t + ms(150)),
                .suppress(.pairedUp)
            )
            t += ms(1000)
        }
        XCTAssertEqual(engine.suppressedPairCount, 3)
    }
}
