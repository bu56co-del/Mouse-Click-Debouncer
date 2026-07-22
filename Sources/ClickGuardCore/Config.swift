//  Config.swift
//  ClickGuardCore
//
//  Command-line configuration. This file is deliberately pure logic — no
//  CoreGraphics, no AppKit, no I/O — so it compiles and unit-tests on any
//  platform.
//
//  Everything here is `public` because ClickGuardCore is a library serving
//  two executables (the CLI and the menu-bar app).

import Foundation

/// The current ClickGuard version, printed by `--version` and at startup.
public let clickGuardVersion = "0.5.1"

/// Which mouse buttons ClickGuard debounces.
///
/// macOS delivers left and right clicks as dedicated event types
/// (`.leftMouseDown`, `.rightMouseUp`, …). *Every* additional button —
/// middle, thumb/side buttons, and so on — arrives as `.otherMouseDown` /
/// `.otherMouseUp`, distinguished only by a numeric button index carried on
/// the event. For configuration purposes we group all of those under `.other`.
public enum DebouncedButton: String, CaseIterable, Sendable {
    case left
    case right
    case other
}

/// Runtime configuration, produced by `Config.parse(arguments:)` (CLI) or
/// built directly (menu-bar app).
public struct Config: Equatable {
    /// A mouse-*down* arriving within this many milliseconds of the previous
    /// mouse-*up* on the same button is treated as switch chatter and
    /// suppressed — together with its matching mouse-up (spec §3.3).
    ///
    /// The up→down gap is the discriminator. Default 80 ms, picked from the
    /// Phase 1 measurement of the actual failing mouse (2026-07-22 session):
    /// its bounces spanned 6.7–64.8 ms — a third of them ABOVE the spec's
    /// provisional 50 — while its genuine double-clicks never went below
    /// 155 ms. 80 sits in the empty band with margin on both sides.
    public var thresholdMs: Int

    /// The buttons the debouncer acts on. Defaults to `.left` only — that is
    /// the failing button on this mouse; healthy buttons pass through
    /// untouched unless explicitly included.
    public var buttons: Set<DebouncedButton>

    /// When true, log every mouse event seen, not just the suppressed ones.
    public var verbose: Bool

    /// Phase-1 behaviour on demand: observe and log everything, suppress
    /// nothing. Used to (re)measure the mouse's chatter distribution.
    public var observeOnly: Bool

    public init(
        thresholdMs: Int = 80,
        buttons: Set<DebouncedButton> = [.left],
        verbose: Bool = false,
        observeOnly: Bool = false
    ) {
        self.thresholdMs = thresholdMs
        self.buttons = buttons
        self.verbose = verbose
        self.observeOnly = observeOnly
    }

    /// The threshold converted to nanoseconds, for comparison against the
    /// monotonic nanosecond timestamps used in the event-tap callback.
    public var thresholdNanos: UInt64 { UInt64(thresholdMs) * 1_000_000 }
}

/// Errors produced while parsing the command line. Each case renders as a
/// human-readable message (printed to stderr by the CLI).
public enum ConfigError: Error, Equatable, CustomStringConvertible {
    case missingValue(option: String)
    case invalidThreshold(String)
    case invalidButton(String)
    case unknownArgument(String)

    public var description: String {
        switch self {
        case .missingValue(let option):
            return "\(option) requires a value (see --help)"
        case .invalidThreshold(let value):
            return "invalid --threshold '\(value)': expected a whole number of "
                + "milliseconds between \(Config.thresholdRange.lowerBound) and "
                + "\(Config.thresholdRange.upperBound)"
        case .invalidButton(let value):
            return "invalid --buttons value '\(value)': expected a comma-separated "
                + "subset of left, right, other — or all"
        case .unknownArgument(let argument):
            return "unknown argument '\(argument)' (see --help)"
        }
    }
}

extension Config {
    /// Accepted values for `--threshold`, in milliseconds. The bounds are a
    /// sanity rail: 0 would disable the tool while appearing to run, and
    /// anything approaching 1000 ms would swallow genuine double-clicks
    /// (which sit around 100–400 ms) and make the mouse feel broken.
    public static let thresholdRange = 1...1000

    /// What the caller should do after parsing.
    public enum ParseOutcome: Equatable {
        case run(Config)
        case showHelp
        case showVersion
    }

    /// Parses command-line arguments (excluding the executable name at
    /// index 0). Pure function: no I/O, fully unit-testable.
    public static func parse(arguments: [String]) throws -> ParseOutcome {
        var config = Config()
        var remaining = arguments[...]

        /// Consumes and returns the value following an option such as
        /// `--threshold`. A next token that itself looks like an option means
        /// the value is missing.
        func value(for option: String) throws -> String {
            guard let next = remaining.first, !next.hasPrefix("--") else {
                throw ConfigError.missingValue(option: option)
            }
            remaining.removeFirst()
            return next
        }

        while let argument = remaining.popFirst() {
            switch argument {
            case "--":
                // `swift run ClickGuard -- --verbose` may forward the "--"
                // separator to us depending on the SwiftPM version; ignore it.
                continue
            case "-h", "--help":
                return .showHelp
            case "--version":
                return .showVersion
            case "-v", "--verbose":
                config.verbose = true
            case "--observe":
                config.observeOnly = true
            case "--threshold":
                let raw = try value(for: "--threshold")
                guard let ms = Int(raw), thresholdRange.contains(ms) else {
                    throw ConfigError.invalidThreshold(raw)
                }
                config.thresholdMs = ms
            case "--buttons":
                config.buttons = try parseButtons(value(for: "--buttons"))
            default:
                throw ConfigError.unknownArgument(argument)
            }
        }
        return .run(config)
    }

    /// Parses a `--buttons` value such as "left", "left,other" or "all".
    private static func parseButtons(_ raw: String) throws -> Set<DebouncedButton> {
        var buttons = Set<DebouncedButton>()
        for part in raw.split(separator: ",") {
            let name = part.trimmingCharacters(in: .whitespaces).lowercased()
            if name == "all" {
                buttons.formUnion(DebouncedButton.allCases)
            } else if let button = DebouncedButton(rawValue: name) {
                buttons.insert(button)
            } else {
                throw ConfigError.invalidButton(String(part))
            }
        }
        guard !buttons.isEmpty else {
            throw ConfigError.invalidButton(raw)
        }
        return buttons
    }

    /// Text for `--help` (also pointed to after a usage error).
    public static let helpText = """
        ClickGuard \(clickGuardVersion) — suppresses mouse-button "chatter": a worn switch \
        registering one physical click as two.

        USAGE:
          clickguard [options]
          (via SwiftPM: swift run ClickGuard -- [options])

        OPTIONS:
          --threshold <ms>  Treat a mouse-down arriving within <ms> milliseconds of the
                            previous mouse-up on the same button as chatter, and suppress
                            it together with its matching mouse-up.
                            Default: 80. Accepted: 1-1000.
                            (Measured on the failing mouse: bounces 6.7-64.8 ms,
                            genuine double-clicks >= 155 ms — 80 splits the gap.)
          --buttons <list>  Comma-separated buttons to debounce: left, right, other, or
                            all. "other" covers middle/side/extra buttons.
                            Default: left.
          --observe         Observe-only mode: suppress nothing, log every button event
                            with its interval (used to measure the chatter distribution).
          -v, --verbose     Also log events that pass through, not just suppressed ones.
          --version         Print the version and exit.
          -h, --help        Show this help and exit.

        ClickGuard needs the Accessibility permission (System Settings → Privacy &
        Security → Accessibility). When launched from a terminal, macOS attributes that
        permission to the terminal app (Terminal, iTerm2, …), not to ClickGuard itself.
        """
}
