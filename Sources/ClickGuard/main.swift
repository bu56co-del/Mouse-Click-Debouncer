//  main.swift
//  ClickGuard (command-line tool)
//
//  Entry point: parse the command line, check the Accessibility permission,
//  start the event tap — actively debouncing by default, observe-only with
//  --observe — and run until Ctrl-C, which prints a session summary.

import Foundation
import ClickGuardCore

/// Prints to stderr. `print()` goes to stdout; errors and instructions for
/// the user belong on stderr so stdout stays clean for the event log.
func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// Main body: verify permission, start the tap, run until Ctrl-C.
func run(with config: Config) {
    let mode = config.observeOnly ? "observe only, NO suppression" : "actively debouncing"
    print("ClickGuard \(clickGuardVersion) — \(mode)")
    print("Configuration:")
    print("  threshold : \(config.thresholdMs) ms")
    // Display in declaration order (left, right, other), not Set order,
    // which is unstable.
    let buttonList = DebouncedButton.allCases
        .filter { config.buttons.contains($0) }
        .map(\.rawValue)
        .joined(separator: ", ")
    if config.observeOnly {
        print("  buttons   : \(buttonList) (observe mode logs ALL buttons regardless)")
    } else {
        print("  buttons   : \(buttonList)")
    }
    print("  verbose   : \(config.verbose ? "on" : "off")")

    #if os(macOS)
    guard isAccessibilityTrusted() else {
        printError("""

            Accessibility permission: NOT granted.

            ClickGuard observes and suppresses mouse events, which macOS only
            allows for processes with the Accessibility permission. A system
            prompt should just have appeared. To grant it:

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

    if config.observeOnly {
        print("""

            Observing mouse buttons — nothing is suppressed in this mode.
            Click around normally for a minute or so. Include:
              * a burst of ordinary single clicks (the chattering button!)
              * a few deliberate double-clicks
              * a few drags (drag-select some icons or text)
            Then press Ctrl-C and paste the log back into the session.
            """)
    } else {
        print("""

            Debouncing is LIVE — chatter pairs on the configured buttons are
            being swallowed. Every suppressed event is logged below.
            Press Ctrl-C to stop and print a summary.
            """)
    }

    // Hand the main thread to the run loop: the tap callback and the Ctrl-C
    // handler both fire here. withExtendedLifetime pins the controller and
    // the signal source for the whole run — the tap holds only an UNRETAINED
    // pointer to the controller (see EventTapController.start()), so the
    // controller must provably outlive the run loop, and a deallocated
    // signal source would cancel itself.
    withExtendedLifetime((controller, sigint)) {
        CFRunLoopRun()
    }

    // CFRunLoopRun() only returns if something explicitly stops the run
    // loop, which nothing does here — but if it ever happens, end
    // gracefully rather than fall off main.
    controller.printSummary()
    #else
    print("Non-macOS platform: the event tap is a macOS-only facility.")
    print("(This build exists to develop and test the pure logic.)")
    #endif
}

// ---- Top-level entry --------------------------------------------------------

// Line-buffer stdout even when it is NOT a terminal (e.g. piped into
// `tee observe.log`). Without this, stdio switches to full buffering for
// non-TTY stdout and the live event log looks frozen until ~4-8 KB have
// accumulated or the process exits.
setvbuf(stdout, nil, _IOLBF, 0)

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
