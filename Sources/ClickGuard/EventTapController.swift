//  EventTapController.swift
//  ClickGuard
//
//  Owns the CGEvent tap: creation, run-loop wiring, the C callback, and the
//  re-enable logic for when macOS turns the tap off.
//
//  Phase 1 behaviour: OBSERVE ONLY. Every event passes through unchanged; we
//  log each mouse down/up with the time since the previous event on the same
//  button. That measures the mouse's real chatter distribution so the
//  suppression threshold can be picked from data (SPEC §4, Phase 1).
//
//  This entire file is macOS-only: CoreGraphics event taps do not exist on
//  other platforms (non-macOS builds compile just the pure logic + tests).

#if os(macOS)

import CoreGraphics
import Foundation

/// Errors from setting up the event tap.
enum EventTapError: Error, CustomStringConvertible {
    case tapCreationFailed
    case runLoopSourceCreationFailed

    var description: String {
        switch self {
        case .tapCreationFailed:
            return """
                Could not create the event tap (CGEvent.tapCreate returned nil).

                This almost always means the Accessibility permission is missing
                or was granted to the wrong app. Check System Settings → Privacy
                & Security → Accessibility: the entry that must be enabled is the
                app that launched ClickGuard (your terminal, when using
                `swift run`). If it is already enabled, toggle it off and on
                again — grants can go stale when the binary changes.
                """
        case .runLoopSourceCreationFailed:
            return "Could not create a run-loop source for the event tap."
        }
    }
}

/// The C-style tap callback. `CGEventTapCallBack` is a C function pointer, so
/// this must be a plain function that CAPTURES NOTHING (SPEC §3.2) — no
/// `self`, no locals. The controller instance travels through `userInfo`:
/// `start()` packs it into an opaque pointer with Unmanaged, and we unwrap it
/// here. This is the standard bridge between C callback APIs and Swift
/// objects.
private func clickGuardTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        // No controller reference — nothing sensible to do; let the event by.
        return Unmanaged.passUnretained(event)
    }
    let controller = Unmanaged<EventTapController>.fromOpaque(userInfo).takeUnretainedValue()
    return controller.handle(type: type, event: event)
}

/// Pads a name to a fixed width so log columns line up.
private func padded(_ text: String, to width: Int = 8) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

final class EventTapController {

    /// CGEvent supports at most 32 mouse buttons (0–31). Fixed-size arrays
    /// keep the callback free of dictionary hashing and reallocation.
    private static let maxButtons = 32

    private let config: Config

    /// Monotonic session start, for the elapsed-seconds column of the log.
    private let startNanos = DispatchTime.now().uptimeNanoseconds

    /// The tap. A CFMachPort over which the window server delivers events.
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    // Per-button observation state, indexed by button number (0 = left,
    // 1 = right, 2 = middle, 3+ = extra buttons).
    //
    // No locks: everything here is touched only on the main thread. The
    // callback fires on the run loop that hosts the tap's source (the main
    // run loop, see start()), and the Ctrl-C summary runs on the main queue.
    private var lastEventNanos = [UInt64](repeating: 0, count: EventTapController.maxButtons)
    private var eventCounts = [Int](repeating: 0, count: EventTapController.maxButtons)
    private var minDownGapNanos = [UInt64](repeating: .max, count: EventTapController.maxButtons)
    private var fastDownCounts = [Int](repeating: 0, count: EventTapController.maxButtons)

    /// How often macOS disabled the tap and we re-enabled it (SPEC §3.5).
    private var reEnableCount = 0

    init(config: Config) {
        self.config = config
    }

    /// Creates the tap, wires it into the main run loop, and enables it.
    func start() throws {
        // Which events we want: exactly the six mouse-button events — no
        // mouse-moved, no scroll. Less traffic through our callback means
        // less risk of slowing input down or hitting the watchdog (SPEC §3.5).
        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue)  |
            (1 << CGEventType.leftMouseUp.rawValue)    |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue)   |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)

        // The four decisions in this call (SPEC §3.1):
        //
        // tap: .cgSessionEventTap — intercept events for THIS login session as
        //     they come out of the window server. (The alternative, the HID
        //     tap, sits below the window server, needs more privileges, and
        //     buys us nothing for clicks.)
        //
        // place: .headInsertEventTap — put us FIRST among session taps, so we
        //     see events before other utilities (LinearMouse etc.) do.
        //
        // options: .defaultTap — an ACTIVE tap, allowed to modify or delete
        //     events. Phase 1 never does either, but creating it this way from
        //     day one proves the permission + plumbing that Phase 3's
        //     suppression will rely on. (.listenOnly taps can never suppress —
        //     SPEC §3.1 calls this the #1 pitfall.)
        //
        // userInfo — the controller, smuggled through the C world as an opaque
        //     pointer (SPEC §3.2). passUnretained: the tap must NOT own the
        //     controller; main.swift keeps it alive for the whole process
        //     (see the withExtendedLifetime there).
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: clickGuardTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            throw EventTapError.tapCreationFailed
        }
        tapPort = tap

        // A CFMachPort delivers through a run-loop source. We attach it to the
        // MAIN run loop — so the callback runs on the main thread, which is
        // what makes the lock-free per-button state above safe.
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            throw EventTapError.runLoopSourceCreationFailed
        }
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        // Taps start out enabled, but be explicit — this is also exactly the
        // call the re-enable path below uses.
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// The per-event brain. Phase 1: log, then ALWAYS pass through unchanged.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // FIRST: the two "the system just turned us off" pseudo-events
        // (SPEC §3.5). macOS delivers these instead of a mouse event when it
        // disables the tap (callback too slow, or certain user-input
        // situations). Left unhandled, ClickGuard would keep running but
        // silently stop seeing anything — especially bad mid-measurement, so
        // this is handled from Phase 1 even though the spec lists it under
        // Phase 3 robustness.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reEnableCount += 1
            let reason = (type == .tapDisabledByTimeout) ? "timeout" : "user input"
            if let tapPort {
                CGEvent.tapEnable(tap: tapPort, enable: true)
                print("!! event tap was disabled by \(reason) — re-enabled (count: \(reEnableCount))")
            } else {
                print("!! event tap was disabled by \(reason) — but no tap port to re-enable")
            }
            return Unmanaged.passUnretained(event)
        }

        // Identify button + direction. Left/right have dedicated event types;
        // every other button shares .otherMouse* and carries its index in the
        // event's mouseEventButtonNumber field (SPEC §3.6).
        let button: Int
        let isDown: Bool
        switch type {
        case .leftMouseDown:  button = 0; isDown = true
        case .leftMouseUp:    button = 0; isDown = false
        case .rightMouseDown: button = 1; isDown = true
        case .rightMouseUp:   button = 1; isDown = false
        case .otherMouseDown, .otherMouseUp:
            button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
            isDown = (type == .otherMouseDown)
        default:
            // Not one of ours (shouldn't happen with our mask); pass it on.
            return Unmanaged.passUnretained(event)
        }

        // Timing (SPEC §3.4): DispatchTime.now().uptimeNanoseconds is
        // monotonic and in genuine nanoseconds on every Mac. We deliberately
        // do NOT use CGEvent.timestamp: that is mach absolute time, whose tick
        // is not 1 ns on Apple Silicon, and treating it as nanoseconds gives
        // silently wrong intervals exactly on the machine this tool targets.
        let now = DispatchTime.now().uptimeNanoseconds

        logAndRecord(button: button, isDown: isDown, now: now)

        // Phase 1: observe only — EVERYTHING passes through unchanged.
        return Unmanaged.passUnretained(event)
    }

    /// Formats one log line and updates the per-button stats.
    ///
    /// Yes, this print()s from the tap callback. That is fine HERE because
    /// button events arrive at human click rates (a few per second), and a
    /// line to stdout costs microseconds. The §3.5 "keep the callback fast"
    /// rule is about not doing slow work per event on high-frequency streams;
    /// we deliberately don't tap mouse-moves or scrolls.
    private func logAndRecord(button: Int, isDown: Bool, now: UInt64) {
        let name = EventTapController.buttonName(button)
        let direction = isDown ? "DOWN" : "UP  "
        let elapsed = String(format: "%9.3f", Double(now - startNanos) / 1_000_000_000)

        guard button >= 0 && button < EventTapController.maxButtons else {
            print("[\(elapsed)] \(padded(name)) \(direction)  (button index outside tracked range)")
            return
        }

        let last = lastEventNanos[button]
        lastEventNanos[button] = now
        eventCounts[button] += 1

        var line = "[\(elapsed)] \(padded(name)) \(direction)"
        if last == 0 {
            line += "        —      (first event on this button)"
        } else {
            let gapNanos = now - last
            line += String(format: "  %9.1f ms", Double(gapNanos) / 1_000_000)
            // For a DOWN, the time since the previous event on this button is
            // (in any normal click sequence) the up→down gap — the chatter
            // discriminator (SPEC §3.3). Flag what the configured threshold
            // WOULD have caught, so chatter pops out of the log visually.
            if isDown {
                if gapNanos < minDownGapNanos[button] {
                    minDownGapNanos[button] = gapNanos
                }
                if gapNanos < config.thresholdNanos {
                    fastDownCounts[button] += 1
                    line += "   <-- FAST: below the \(config.thresholdMs) ms threshold"
                }
            }
        }
        print(line)
    }

    /// Printed when the user stops with Ctrl-C: a compact recap to eyeball
    /// before pasting the full log for analysis.
    func printSummary() {
        print("")
        print("---- observation summary ----")
        var sawAnything = false
        for button in 0..<EventTapController.maxButtons where eventCounts[button] > 0 {
            sawAnything = true
            var line = "\(padded(EventTapController.buttonName(button))) \(eventCounts[button]) events"
            if minDownGapNanos[button] != .max {
                line += String(
                    format: ", smallest gap before a DOWN: %.1f ms",
                    Double(minDownGapNanos[button]) / 1_000_000
                )
                line += ", \(fastDownCounts[button]) below \(config.thresholdMs) ms"
            }
            print(line)
        }
        if !sawAnything {
            print("no mouse-button events observed")
        }
        if reEnableCount > 0 {
            print("note: the tap was re-enabled \(reEnableCount) time(s) — mention this when pasting the log")
        }
        print("-----------------------------")
    }

    private static func buttonName(_ button: Int) -> String {
        switch button {
        case 0: return "left"
        case 1: return "right"
        case 2: return "middle"
        default: return "button\(button)"
        }
    }
}

#endif
