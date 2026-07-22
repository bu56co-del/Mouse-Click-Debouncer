//  Config.swift
//  ClickGuard
//
//  Command-line configuration. This file is deliberately pure logic — no
//  CoreGraphics, no AppKit, no I/O — so it compiles and unit-tests on any
//  platform, not just macOS.

import Foundation

/// The current ClickGuard version, printed by `--version` and at startup.
let clickGuardVersion = "0.1.0"

/// Which mouse buttons ClickGuard debounces.
///
/// macOS delivers left and right clicks as dedicated event types
/// (`.leftMouseDown`, `.rightMouseUp`, …). *Every* additional button —
/// middle, thumb/side buttons, and so on — arrives as `.otherMouseDown` /
/// `.otherMouseUp`, distinguished only by a numeric button index carried on
/// the event. For configuration purposes we group all of those under `.other`.
enum DebouncedButton: String, CaseIterable {
    case left
    case right
    case other
}

/// Runtime configuration, produced by `Config.parse(arguments:)`.
struct Config: Equatable {
    /// A mouse-*down* arriving within this many milliseconds of the previous
    /// mouse-*up* on the same button is treated as switch chatter and
    /// suppressed — together with its matching mouse-up (spec §3.3).
    ///
    /// The up→down gap is the discriminator: chatter is typically < 30 ms,
    /// while genuine double-clicks land around 100–400 ms.
    var thresholdMs: Int = 50

    /// The buttons the debouncer acts on. Defaults to `.left` only — that is
    /// the failing button on this mouse; healthy buttons pass through
    /// untouched unless explicitly included.
    var buttons: Set<DebouncedButton> = [.left]

    /// When true, log every mouse event seen, not just the suppressed ones.
    var verbose: Bool = false

    /// The threshold converted to nanoseconds, for comparison against the
    /// monotonic nanosecond timestamps used in the event-tap callback.
    var thresholdNanos: UInt64 { UInt64(thresholdMs) * 1_000_000 }
}

/// Errors produced while parsing the command line. Each case renders as a
/// human-readable message (printed to stderr by main.swift).
enum ConfigError: Error, Equatable, CustomStringConvertible {
    case missingValue(option: String)
    case invalidThreshold(String)
    case invalidButton(String)
    case unknownArgument(String)

    var description: String {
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
    static let thresholdRange = 1...1000

    /// What the caller should do after parsing.
    enum ParseOutcome: Equatable {
        case run(Config)
        case showHelp
        case showVersion
    }

    /// Parses command-line arguments (excluding the executable name at
    /// index 0). Pure function: no I/O, fully unit-testable.
    static func parse(arguments: [String]) throws -> ParseOutcome {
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
    static let helpText = """
        ClickGuard \(clickGuardVersion) — suppresses mouse-button "chatter": a worn switch \
        registering one physical click as two.

        USAGE:
          clickguard [options]
          (via SwiftPM: swift run ClickGuard -- [options])

        OPTIONS:
          --threshold <ms>  Treat a mouse-down arriving within <ms> milliseconds of the
                            previous mouse-up on the same button as chatter, and suppress
                            it together with its matching mouse-up.
                            Default: 50. Accepted: 1-1000.
                            (Chatter is typically < 30 ms; genuine double-clicks are
                            ~100-400 ms, so 50 leaves margin on both sides.)
          --buttons <list>  Comma-separated buttons to debounce: left, right, other, or
                            all. "other" covers middle/side/extra buttons.
                            Default: left.
          -v, --verbose     Log every mouse event, not just suppressed ones.
          --version         Print the version and exit.
          -h, --help        Show this help and exit.

        ClickGuard needs the Accessibility permission (System Settings → Privacy &
        Security → Accessibility). When launched from a terminal, macOS attributes that
        permission to the terminal app (Terminal, iTerm2, …), not to ClickGuard itself.
        """
}
