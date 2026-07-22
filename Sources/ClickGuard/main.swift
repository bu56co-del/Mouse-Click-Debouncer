//  main.swift
//  ClickGuard
//
//  Entry point. Phase 1 scope: parse the command line, check the
//  Accessibility permission, start the OBSERVE-ONLY event tap (nothing is
//  suppressed yet), log every mouse button event with its interval, and print
//  a summary on Ctrl-C.

import Foundation

#if os(macOS)
// ApplicationServices provides AXIsProcessTrustedWithOptions — the
// Accessibility-permission check — and re-exports CoreGraphics, which the
// event tap in EventTapController.swift builds on. AppKit stays out until
// the Phase 4 menu-bar app.
import ApplicationServices
#endif

/// Prints to stderr. `print()` goes to stdout; errors and instructions for
/// the user belong on stderr so stdout stays clean for the event log.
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

/// Phase 1 body: verify permission, start the observe-only tap, run until
/// Ctrl-C.
func run(with config: Config) {
    print("ClickGuard \(clickGuardVersion) — phase 1 (observe only, NO suppression)")
    print("Configuration:")
    print("  threshold : \(config.thresholdMs) ms (phase 1 only FLAGS gaps below this — nothing is blocked)")
    // Display in declaration order (left, right, other), not Set order,
    // which is unstable.
    let buttonList = DebouncedButton.allCases
        .filter { config.buttons.contains($0) }
        .map(\.rawValue)
        .joined(separator: ", ")
    print("  buttons   : \(buttonList) (phase 1 observes ALL buttons regardless — more data is better)")
    print("  verbose   : \(config.verbose ? "on" : "off") (phase 1 logs every event regardless)")

    #if os(macOS)
    guard isAccessibilityTrusted() else {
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
    print("Accessibility permission: granted.")

    let controller = EventTapController(config: config)
    do {
        try controller.start()
    } catch {
        printError("error: \(error)")
        exit(1)
    }

    // Stop on Ctrl-C via a dispatch signal source so the summary can be
    // printed first. A raw C signal handler must not call print() — most of
    // the runtime is not async-signal-safe — so: suppress the default
    // delivery and let the main queue handle it like a normal closure.
    signal(SIGINT, SIG_IGN)
    let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sigint.setEventHandler {
        controller.printSummary()
        exit(0)
    }
    sigint.resume()

    print("""

        Observing mouse buttons — nothing is suppressed in this phase.
        Click around normally for a minute or so. Include:
          * a burst of ordinary single clicks (the chattering button!)
          * a few deliberate double-clicks
          * a few drags (drag-select some icons or text)
        Then press Ctrl-C and paste the log back into the session.
        """)

    // Hand the main thread to the run loop: the tap callback and the Ctrl-C
    // handler both fire here. withExtendedLifetime pins the controller and
    // the signal source for the whole run — the tap holds only an UNRETAINED
    // pointer to the controller (see start()), so the controller must
    // provably outlive the run loop, and a deallocated signal source would
    // cancel itself.
    withExtendedLifetime((controller, sigint)) {
        CFRunLoopRun()
    }

    // CFRunLoopRun() only returns if something explicitly stops the run
    // loop, which nothing does in phase 1 — but if it ever happens, end
    // gracefully rather than fall off main.
    controller.printSummary()
    #else
    print("Non-macOS platform: the event tap is a macOS-only facility;")
    print("nothing to observe here. (This build exists to develop and test")
    print("the pure logic.)")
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
