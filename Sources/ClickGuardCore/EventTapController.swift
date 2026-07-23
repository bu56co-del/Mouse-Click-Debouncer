//  EventTapController.swift
//  ClickGuardCore
//
//  Owns the CGEvent tap: creation, run-loop wiring, the C callback, the
//  re-enable logic for when macOS turns the tap off — and, since Phase 3,
//  feeding every event through the DebounceEngine and actually suppressing
//  what it flags as chatter.
//
//  Two modes:
//    * suppress (default): chatter pairs are swallowed; every suppressed
//      event is logged with its interval. --verbose additionally logs the
//      events that pass through.
//    * observe (--observe): Phase-1 behaviour — nothing is suppressed, every
//      event is logged with the gap since the previous event on its button,
//      and gaps the threshold WOULD catch are flagged. Used for measuring.
//
//  This entire file is macOS-only: CoreGraphics event taps do not exist on
//  other platforms (non-macOS builds compile just the pure logic + tests).

#if os(macOS)

import CoreGraphics
import Foundation

/// Errors from setting up the event tap.
public enum EventTapError: Error, CustomStringConvertible {
    case tapCreationFailed
    case runLoopSourceCreationFailed

    public var description: String {
        switch self {
        case .tapCreationFailed:
            return """
                Could not create the event tap (CGEvent.tapCreate returned nil).

                This almost always means the Accessibility permission is missing
                or was granted to the wrong app. Check System Settings → Privacy
                & Security → Accessibility: the entry that must be enabled is the
                app that launched ClickGuard (your terminal, when using
                `swift run`; the ClickGuard app itself when using the menu-bar
                version). If it is already enabled, toggle it off and on again —
                grants can go stale when the binary changes.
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

public final class EventTapController {

    private var config: Config

    /// The pure decision logic (SPEC §3.3). All state the debouncer needs
    /// lives in here; the controller only translates CGEvents in and
    /// pass/suppress out.
    private var engine: DebounceEngine

    /// Repairs the system click-sequence numbering after suppressions —
    /// deleting a bounce cannot renumber the clickCount macOS already
    /// assigned to the events that follow it (see ClickChainRepairer.swift).
    private var chainRepairer = ClickChainRepairer()

    /// Monotonic session start, for the elapsed-seconds column of the log.
    private let startNanos = DispatchTime.now().uptimeNanoseconds

    /// The tap. A CFMachPort over which the window server delivers events.
    private var tapPort: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    /// True while the user (via the menu-bar toggle) has ClickGuard switched
    /// off. Distinguishes "we disabled the tap on purpose" from "macOS
    /// disabled it and we must re-enable" (SPEC §3.5).
    private var intentionallyDisabled = false

    // Per-button observation state, indexed by button number (0 = left,
    // 1 = right, 2 = middle, 3+ = extra buttons). This is logging/statistics
    // state only — debounce state lives in the engine.
    //
    // No locks: everything here is touched only on the main thread. The
    // callback fires on the run loop that hosts the tap's source (the main
    // run loop, see start()), and the summary/menu paths run on the main
    // queue.
    private var lastEventNanos = [UInt64](repeating: 0, count: DebounceEngine.maxButtons)
    private var eventCounts = [Int](repeating: 0, count: DebounceEngine.maxButtons)
    private var minDownGapNanos = [UInt64](repeating: .max, count: DebounceEngine.maxButtons)
    private var fastDownCounts = [Int](repeating: 0, count: DebounceEngine.maxButtons)

    /// How often macOS disabled the tap and we re-enabled it (SPEC §3.5).
    public private(set) var reEnableCount = 0

    /// Chatter pairs swallowed this session (from the engine; feeds the
    /// menu-bar counter).
    public var suppressedPairCount: Int { engine.suppressedPairCount }

    /// False while the menu-bar toggle has ClickGuard switched off.
    public var isEnabled: Bool { !intentionallyDisabled }

    public init(config: Config) {
        self.config = config
        self.engine = DebounceEngine(
            thresholdNanos: config.thresholdNanos,
            debouncedButtons: config.buttons
        )
    }

    /// Creates the tap, wires it into the main run loop, and enables it.
    public func start() throws {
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
        //     events. Returning nil from the callback is what suppression IS;
        //     a .listenOnly tap could never do it (SPEC §3.1's #1 pitfall).
        //
        // userInfo — the controller, smuggled through the C world as an opaque
        //     pointer (SPEC §3.2). passUnretained: the tap must NOT own the
        //     controller; the executable keeps it alive for the whole process
        //     (see withExtendedLifetime in the CLI, or the app delegate's
        //     stored property).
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
        // what makes the lock-free state in this class safe.
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            throw EventTapError.runLoopSourceCreationFailed
        }
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)

        // Taps start out enabled, but be explicit — this is also exactly the
        // call the re-enable path below uses.
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Menu-bar toggle (phase 4): switches the tap itself on/off. Off means
    /// ClickGuard is inert — zero involvement in event delivery.
    public func setEnabled(_ enabled: Bool) {
        intentionallyDisabled = !enabled
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: enabled)
        }
        print(enabled ? "ClickGuard enabled — suppressing again."
                      : "ClickGuard disabled — all events pass through untouched.")
    }

    /// Menu-bar threshold control (phase 4): takes effect immediately.
    public func setThreshold(ms: Int) {
        config.thresholdMs = ms
        engine.thresholdNanos = config.thresholdNanos
        print("Threshold changed to \(ms) ms.")
    }

    public var thresholdMs: Int { config.thresholdMs }

    /// The per-event brain: classify the event, ask the engine, log, and
    /// tell CoreGraphics to deliver or swallow.
    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // FIRST: the two "the system just turned us off" pseudo-events
        // (SPEC §3.5). macOS delivers these instead of a mouse event when it
        // disables the tap (callback too slow, or certain user-input
        // situations). Left unhandled, ClickGuard would keep running but
        // silently stop working. Re-enable — unless WE disabled the tap on
        // purpose via the menu toggle.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if !intentionallyDisabled {
                reEnableCount += 1
                let reason = (type == .tapDisabledByTimeout) ? "timeout" : "user input"
                if let tapPort {
                    CGEvent.tapEnable(tap: tapPort, enable: true)
                    print("!! event tap was disabled by \(reason) — re-enabled (count: \(reEnableCount))")
                }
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

        // Timing (SPEC §3.4): use the KERNEL's per-event timestamp —
        // CGEvent.timestamp is mach absolute time stamped when the event was
        // generated, converted to nanoseconds via mach_timebase_info (the
        // spec's sanctioned path; raw mach ticks are NOT nanoseconds on
        // Apple Silicon). Why not "now" at callback time: if the main thread
        // ever stalls across an up→down pair, the queued events would drain
        // back-to-back and a genuine double-click would measure as a
        // near-zero gap — apparent chatter. Kernel stamps are immune to
        // drain delays. Synthetic events posted without a timestamp (zero)
        // fall back to the current uptime clock; both share the same mach
        // uptime epoch, so all arithmetic stays in one domain.
        let machTimestamp = event.timestamp
        let now = machTimestamp != 0
            ? MachTime.nanos(fromMachAbsolute: machTimestamp)
            : DispatchTime.now().uptimeNanoseconds

        // Observation/statistics bookkeeping (both modes): the gap since the
        // previous event on this button, which for a DOWN is the up→down
        // interval — the chatter discriminator.
        let gapNanos = observedGap(button: button, isDown: isDown, now: now)

        // Observe mode: Phase-1 behaviour, nothing suppressed, everything
        // logged.
        if config.observeOnly {
            logObserved(button: button, isDown: isDown, gapNanos: gapNanos)
            return Unmanaged.passUnretained(event)
        }

        // Suppress mode: ask the pure engine (SPEC §3.3).
        let decision = engine.decide(button: button, isDown: isDown, timestampNanos: now)

        // Repair the click chain BEFORE delivery: macOS numbered this event's
        // clickCount upstream, counting any bounce we suppressed, so passed
        // events after a suppression must be renumbered to what a healthy
        // mouse would have produced (word-select stays word-select).
        let clickState = event.getIntegerValueField(.mouseEventClickState)
        if let corrected = chainRepairer.correctedClickState(
            button: button,
            isDown: isDown,
            clickState: clickState,
            suppressed: decision != .pass
        ) {
            event.setIntegerValueField(.mouseEventClickState, value: corrected)
        }

        switch decision {
        case .pass:
            if config.verbose {
                logPassed(button: button, isDown: isDown, gapNanos: gapNanos)
            }
            return Unmanaged.passUnretained(event)

        case .suppress(.chatterDown(let chatterGap)):
            logLine(
                button: button,
                direction: isDown,
                text: String(
                    format: "SUPPRESSED chatter down (gap %.1f ms < \(config.thresholdMs) ms)",
                    Double(chatterGap) / 1_000_000
                )
            )
            // Returning nil is the suppression: CoreGraphics drops the event
            // and no application ever sees it (SPEC §3.1).
            return nil

        case .suppress(.pairedUp):
            logLine(
                button: button,
                direction: isDown,
                text: "SUPPRESSED matching up (keeps the down/up pair balanced)"
            )
            return nil
        }
    }

    // MARK: - Logging & statistics
    //
    // Yes, these print() from the tap callback. That is fine HERE because
    // button events arrive at human click rates (a few per second), and a
    // line to stdout costs microseconds. The §3.5 "keep the callback fast"
    // rule is about not doing slow work per event on high-frequency streams;
    // we deliberately don't tap mouse-moves or scrolls.

    /// Updates the per-button logging state and returns the gap since the
    /// previous event on this button (nil for the first event, or for button
    /// indices outside the tracked range).
    private func observedGap(button: Int, isDown: Bool, now: UInt64) -> UInt64? {
        guard button >= 0 && button < DebounceEngine.maxButtons else { return nil }
        let last = lastEventNanos[button]
        lastEventNanos[button] = now
        eventCounts[button] += 1
        guard last != 0, now >= last else { return nil }
        let gap = now - last
        if isDown {
            if gap < minDownGapNanos[button] { minDownGapNanos[button] = gap }
            if gap < config.thresholdNanos { fastDownCounts[button] += 1 }
        }
        return gap
    }

    private func logObserved(button: Int, isDown: Bool, gapNanos: UInt64?) {
        var text: String
        if let gapNanos {
            text = String(format: "%9.1f ms", Double(gapNanos) / 1_000_000)
            if isDown && gapNanos < config.thresholdNanos {
                text += "   <-- FAST: below the \(config.thresholdMs) ms threshold"
            }
        } else {
            text = "      —      (first event on this button)"
        }
        logLine(button: button, direction: isDown, text: text)
    }

    private func logPassed(button: Int, isDown: Bool, gapNanos: UInt64?) {
        let text: String
        if let gapNanos {
            text = String(format: "%9.1f ms", Double(gapNanos) / 1_000_000)
        } else {
            text = "      —      (first event on this button)"
        }
        logLine(button: button, direction: isDown, text: text)
    }

    private func logLine(button: Int, direction isDown: Bool, text: String) {
        let elapsed = String(
            format: "%9.3f",
            Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000_000
        )
        let name = padded(EventTapController.buttonName(button))
        print("[\(elapsed)] \(name) \(isDown ? "DOWN" : "UP  ")  \(text)")
    }

    /// Printed when the CLI stops with Ctrl-C: a compact recap.
    public func printSummary() {
        print("")
        print("---- session summary ----")
        var sawAnything = false
        for button in 0..<DebounceEngine.maxButtons where eventCounts[button] > 0 {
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
        if !config.observeOnly {
            print("suppressed chatter pairs: \(engine.suppressedPairCount)")
        }
        if reEnableCount > 0 {
            print("note: the tap was re-enabled \(reEnableCount) time(s) after a system disable")
        }
        print("-------------------------")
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
