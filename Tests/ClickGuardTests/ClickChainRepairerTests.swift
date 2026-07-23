//  ClickChainRepairerTests.swift
//  ClickGuardTests
//
//  The click-sequence repair: macOS numbers clicks upstream of the tap, so
//  after a suppressed bounce the FOLLOWING events carry inflated clickCounts
//  unless rewritten. Pure logic — tested here without a mouse.

import XCTest
@testable import ClickGuardCore

final class ClickChainRepairerTests: XCTestCase {

    func testHealthyChainIsNeverTouched() {
        var repairer = ClickChainRepairer()
        // Ordinary double-click: down/up 1, down/up 2 — no suppressions.
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 2, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 2, suppressed: false))
    }

    func testEventsAfterSuppressedBounceAreRenumbered() {
        // The audit's exact scenario: click, bounce (suppressed as cs=2),
        // then a genuine double-click — which the system numbered 3 and 4.
        var repairer = ClickChainRepairer()
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 1, suppressed: false))
        // Bounce pair, suppressed:
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 2, suppressed: true))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 2, suppressed: true))
        // Genuine double-click: 3→2, 4→3 (the numbering a healthy mouse
        // would have produced, since the chain itself stays alive).
        XCTAssertEqual(repairer.correctedClickState(button: 0, isDown: true, clickState: 3, suppressed: false), 2)
        XCTAssertEqual(repairer.correctedClickState(button: 0, isDown: false, clickState: 3, suppressed: false), 2)
        XCTAssertEqual(repairer.correctedClickState(button: 0, isDown: true, clickState: 4, suppressed: false), 3)
        XCTAssertEqual(repairer.correctedClickState(button: 0, isDown: false, clickState: 4, suppressed: false), 3)
    }

    func testFreshChainResetsTheCorrection() {
        var repairer = ClickChainRepairer()
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 2, suppressed: true))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 2, suppressed: true))
        // Long pause — the system starts a new chain at 1. No rewrite, and
        // the old suppression no longer counts.
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 2, suppressed: false))
    }

    func testChainStartedByASuppressedBounce() {
        // A bounce so late it opens a fresh chain (cs=1, suppressed): the
        // next genuine click gets numbered 2 by the system but must read 1.
        var repairer = ClickChainRepairer()
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 1, suppressed: true))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 1, suppressed: true))
        XCTAssertEqual(repairer.correctedClickState(button: 0, isDown: true, clickState: 2, suppressed: false), 1)
        XCTAssertEqual(repairer.correctedClickState(button: 0, isDown: false, clickState: 2, suppressed: false), 1)
    }

    func testCorrectionNeverGoesBelowOne() {
        var repairer = ClickChainRepairer()
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 2, suppressed: true))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 2, suppressed: true))
        // A weird upstream cs of 2 after one suppression maps to 1, never 0.
        XCTAssertEqual(repairer.correctedClickState(button: 0, isDown: false, clickState: 2, suppressed: false), 1)
    }

    func testButtonsAreIndependentAndOutOfRangeIgnored() {
        var repairer = ClickChainRepairer()
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: false, clickState: 1, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: 0, isDown: true, clickState: 2, suppressed: true))
        // Right button's chain is untouched by left's suppression.
        XCTAssertNil(repairer.correctedClickState(button: 1, isDown: true, clickState: 2, suppressed: false))
        // Out-of-range indices are ignored entirely.
        XCTAssertNil(repairer.correctedClickState(button: 64, isDown: true, clickState: 5, suppressed: false))
        XCTAssertNil(repairer.correctedClickState(button: -1, isDown: true, clickState: 5, suppressed: false))
    }
}
