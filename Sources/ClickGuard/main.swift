//  main.swift
//  ClickGuard
//
//  Entry point. Phase 0 scope: parse the command line, check the
//  Accessibility permission (prompting if needed), print the effective
//  configuration, and exit. The event tap itself lands in Phase 1.

import Foundation

#if os(macOS)
// ApplicationServices provides AXIsProcessTrustedWithOptions — the
// Accessibility-permission check. CoreGraphics (the event tap) joins in
// Phase 1; AppKit stays out until the Phase 4 menu-bar app.
import ApplicationServices
#endif

/// Prints to stderr. `print()` goes to stdout; errors and instructions for
/// the user belong on stderr so stdout stays clean for event logging later.
func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

#if os(macOS)
/// Checks whether this process may use Accessibility features — which is what
/// CGEvent taps that modify or suppress events require.
///
/// `AXIsProcessTrustedWithOptions` returns the *current* trust state
/// immediately. Passing `kAXTrustedCheckOptionPrompt = true` additionally
/// makes macOS show the standard "would like to control this computer using
/// accessibility features" dialog the first time this process asks — but the
/// function does NOT wait for the user's answer. So on a first run the flow
/// is: the prompt appears, we return false and print instructions, the user
/// grants access in System Settings, the user runs ClickGuard again.
///
/// Gotcha (also in the README): for a CLI started from a terminal, macOS
/// attributes the permission to the *terminal application* (Terminal.app,
/// iTerm2, …) — the "responsible process" — not to the ClickGuard binary.
func isAccessibilityTrusted() -> Bool {
    // kAXTrustedCheckOptionPrompt is a C-level CFString constant, imported
    // into Swift as Unmanaged<CFString>. takeUnretainedValue() borrows it
    // without touching its retain count — correct for a constant that lives
    // for the whole process.
    let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    let options = [promptKey: true] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
}
#endif

/// Phase 0 body: report configuration and permission state, then exit.
func run(with config: Config) {
    print("ClickGuard \(clickGuardVersion) — phase 0 (scaffold)")
    print("Configuration:")
    print("  threshold : \(config.thresholdMs) ms")
    // Display in declaration order (left, right, other), not Set order,
    // which is unstable.
    let buttonList = DebouncedButton.allCases
        .filter { config.buttons.contains($0) }
        .map(\.rawValue)
        .joined(separator: ", ")
    print("  buttons   : \(buttonList)")
    print("  verbose   : \(config.verbose ? "on" : "off")")

    #if os(macOS)
    if isAccessibilityTrusted() {
        print("Accessibility permission: granted.")
        print("Phase 0 ends here — the event tap arrives in Phase 1. Exiting.")
    } else {
        printError("""

            Accessibility permission: NOT granted.

            ClickGuard observes (and, from Phase 3, suppresses) mouse events,
            which macOS only allows for processes with the Accessibility
            permission. A system prompt should just have appeared. To grant it:

              1. Open  System Settings → Privacy & Security → Accessibility
              2. Enable the app you launched ClickGuard from.
                 NOTE: when run from a terminal, the permission attaches to the
                 terminal app (e.g. Terminal or iTerm2), NOT to ClickGuard.
              3. Run ClickGuard again.
            """)
        exit(1)
    }
    #else
    print("Non-macOS platform: skipping the Accessibility check.")
    print("(This build exists only to develop and test the pure logic;")
    print(" the event tap is a macOS-only facility.)")
    #endif
}

// ---- Top-level entry --------------------------------------------------------

do {
    let outcome = try Config.parse(arguments: Array(CommandLine.arguments.dropFirst()))
    switch outcome {
    case .showHelp:
        print(Config.helpText)
    case .showVersion:
        print("ClickGuard \(clickGuardVersion)")
    case .run(let config):
        run(with: config)
    }
} catch {
    printError("error: \(error)")
    printError("Run with --help for usage.")
    exit(2)
}
