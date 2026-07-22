//  ConfigTests.swift
//  ClickGuardTests
//
//  Phase 0 covers only Config parsing (pure logic). The important tests —
//  DebounceEngine behaviour — arrive together with the engine in Phase 2.

import XCTest
@testable import ClickGuardCore

final class ConfigTests: XCTestCase {

    // MARK: - Defaults

    func testNoArgumentsYieldsDefaults() throws {
        XCTAssertEqual(try Config.parse(arguments: []), .run(Config()))
    }

    func testDefaultValues() {
        // 80 ms: tuned from the Phase 1 measurement of the actual mouse
        // (bounces up to 64.8 ms, genuine double-clicks from 155 ms).
        let config = Config()
        XCTAssertEqual(config.thresholdMs, 80)
        XCTAssertEqual(config.buttons, [.left])
        XCTAssertFalse(config.verbose)
        XCTAssertFalse(config.observeOnly)
    }

    func testThresholdNanosConversion() {
        XCTAssertEqual(Config(thresholdMs: 50).thresholdNanos, 50_000_000)
        XCTAssertEqual(Config(thresholdMs: 1).thresholdNanos, 1_000_000)
    }

    // MARK: - --threshold

    func testThresholdParsing() throws {
        XCTAssertEqual(
            try Config.parse(arguments: ["--threshold", "80"]),
            .run(Config(thresholdMs: 80))
        )
    }

    func testThresholdBoundsAccepted() throws {
        XCTAssertEqual(
            try Config.parse(arguments: ["--threshold", "1"]),
            .run(Config(thresholdMs: 1))
        )
        XCTAssertEqual(
            try Config.parse(arguments: ["--threshold", "1000"]),
            .run(Config(thresholdMs: 1000))
        )
    }

    func testThresholdRejectsNonNumbers() {
        XCTAssertThrowsError(try Config.parse(arguments: ["--threshold", "fast"])) { error in
            XCTAssertEqual(error as? ConfigError, .invalidThreshold("fast"))
        }
    }

    func testThresholdRejectsOutOfRange() {
        XCTAssertThrowsError(try Config.parse(arguments: ["--threshold", "0"]))
        XCTAssertThrowsError(try Config.parse(arguments: ["--threshold", "-5"]))
        XCTAssertThrowsError(try Config.parse(arguments: ["--threshold", "1001"]))
    }

    func testThresholdMissingValue() {
        XCTAssertThrowsError(try Config.parse(arguments: ["--threshold"])) { error in
            XCTAssertEqual(error as? ConfigError, .missingValue(option: "--threshold"))
        }
        // A following option is not a value.
        XCTAssertThrowsError(try Config.parse(arguments: ["--threshold", "--verbose"])) { error in
            XCTAssertEqual(error as? ConfigError, .missingValue(option: "--threshold"))
        }
    }

    // MARK: - --buttons

    func testButtonsParsing() throws {
        XCTAssertEqual(
            try Config.parse(arguments: ["--buttons", "right,other"]),
            .run(Config(buttons: [.right, .other]))
        )
    }

    func testButtonsAll() throws {
        XCTAssertEqual(
            try Config.parse(arguments: ["--buttons", "all"]),
            .run(Config(buttons: Set(DebouncedButton.allCases)))
        )
    }

    func testButtonsAcceptSpacesAndMixedCase() throws {
        XCTAssertEqual(
            try Config.parse(arguments: ["--buttons", " Left, RIGHT "]),
            .run(Config(buttons: [.left, .right]))
        )
    }

    func testButtonsRejectUnknownNames() {
        XCTAssertThrowsError(try Config.parse(arguments: ["--buttons", "left,middle"])) { error in
            XCTAssertEqual(error as? ConfigError, .invalidButton("middle"))
        }
    }

    func testButtonsRejectEmptyList() {
        XCTAssertThrowsError(try Config.parse(arguments: ["--buttons", ","]))
        XCTAssertThrowsError(try Config.parse(arguments: ["--buttons"]))
    }

    // MARK: - Flags and combinations

    func testVerboseFlag() throws {
        XCTAssertEqual(try Config.parse(arguments: ["--verbose"]), .run(Config(verbose: true)))
        XCTAssertEqual(try Config.parse(arguments: ["-v"]), .run(Config(verbose: true)))
    }

    func testObserveFlag() throws {
        XCTAssertEqual(
            try Config.parse(arguments: ["--observe"]),
            .run(Config(observeOnly: true))
        )
    }

    func testCombinedArguments() throws {
        XCTAssertEqual(
            try Config.parse(arguments: ["--threshold", "35", "--buttons", "left,right", "-v"]),
            .run(Config(thresholdMs: 35, buttons: [.left, .right], verbose: true))
        )
        XCTAssertEqual(
            try Config.parse(arguments: ["--observe", "--threshold", "40"]),
            .run(Config(thresholdMs: 40, observeOnly: true))
        )
    }

    func testHelpAndVersionShortCircuit() throws {
        XCTAssertEqual(try Config.parse(arguments: ["--help"]), .showHelp)
        XCTAssertEqual(try Config.parse(arguments: ["-h"]), .showHelp)
        XCTAssertEqual(try Config.parse(arguments: ["--version"]), .showVersion)
        // Whichever of --help/--version is reached first wins; arguments
        // after it are not validated.
        XCTAssertEqual(try Config.parse(arguments: ["--verbose", "--help"]), .showHelp)
    }

    func testUnknownArgumentRejected() {
        XCTAssertThrowsError(try Config.parse(arguments: ["--frobnicate"])) { error in
            XCTAssertEqual(error as? ConfigError, .unknownArgument("--frobnicate"))
        }
    }

    func testBareDoubleDashIgnored() throws {
        // Some SwiftPM versions forward the `--` separator from
        // `swift run ClickGuard -- --verbose`; the parser skips it.
        XCTAssertEqual(
            try Config.parse(arguments: ["--", "--verbose"]),
            .run(Config(verbose: true))
        )
    }
}
