//  DebounceEngine.swift
//  ClickGuardCore
//
//  ALL of the debounce decision logic, exactly as specified in SPEC §3.3 —
//  and nothing else. Pure: takes (button, isDown, timestampNanos), returns a
//  decision. No CoreGraphics types, no I/O, no clock access — which is what
//  makes it fully unit-testable without a mouse (SPEC §2 design rule).
//
//  The algorithm, per button:
//
//    on DOWN:  if now − lastUpNanos < threshold   → chatter!
//                 suppress it, and remember to suppress the matching up.
//              else pass, and clear any stale suppress-next-up flag.
//
//    on UP:    if the suppress-next-up flag is set → suppress it (this is
//                 the partner of a suppressed down; letting it through would
//                 give apps an unbalanced up-without-down).
//              else pass, and record this as the button's lastUpNanos.
//
//  The measured interval is deliberately last-UP → next-DOWN (not down→down):
//  that is the gap that collapses to near zero during switch chatter, and it
//  cleanly separates chatter (< ~30 ms) from genuine double-clicks
//  (~100–400 ms).
//
//  Known property of the spec algorithm (kept intentionally): suppressed ups
//  do not move lastUpNanos, so a burst of *multiple* bounces is measured
//  against the last REAL up. Every bounce inside `threshold` of that real up
//  is caught; a pathological bounce train longer than the threshold could
//  leak its tail. Single-bounce chatter — the common failure mode — is fully
//  covered. If observation data ever shows longer trains, raise --threshold.
//
//  One deliberate refinement over SPEC §3.3's literal algorithm: the
//  suppress-the-matching-up flag is TIME-BOUNDED. The spec's unconditioned
//  flag assumes the suppressed down's partner up follows within the bounce
//  cycle (it does, for release-side chatter). But the Phase 1 measurement
//  showed PRESS-side bounces too: a bounce at the start of a press that the
//  user then holds (e.g. a suppressed down whose up came 449–1441 ms later).
//  Under the literal rule that late up — the user's REAL release — would be
//  swallowed, leaving apps with a dead drag and the engine with a stale
//  reference up. So: an up arriving more than `threshold` after the
//  suppressed down is treated as a real release and passes (a stray up is
//  harmless to apps; a swallowed real release is not).

/// The engine's verdict for one event.
public enum DebounceDecision: Equatable {
    /// Deliver the event to applications unchanged.
    case pass
    /// Swallow the event (the tap callback returns nil to CoreGraphics).
    case suppress(SuppressReason)
}

/// Why an event was swallowed — carried so the caller can log usefully.
public enum SuppressReason: Equatable {
    /// A mouse-down that followed the previous (passed) mouse-up on the same
    /// button faster than the threshold — the chatter signature. Carries the
    /// measured up→down gap for logging.
    case chatterDown(gapNanos: UInt64)
    /// The mouse-up belonging to a suppressed down (see §3.3: suppress the
    /// PAIR, never just the down).
    case pairedUp
}

public struct DebounceEngine {
    /// CGEvent supports mouse buttons 0–31; state is a fixed-size array so
    /// the hot path never allocates or hashes.
    public static let maxButtons = 32

    /// The chatter threshold in nanoseconds. Mutable so the menu-bar app can
    /// adjust it live; per-button state survives a threshold change.
    public var thresholdNanos: UInt64

    /// Precomputed per-button-index enablement (index 0 = left, 1 = right,
    /// 2+ = the "other" group). Buttons not enabled are never touched.
    private let debounced: [Bool]

    private var states: [ButtonState]

    /// How many chatter pairs (down + its up) have been suppressed since this
    /// engine was created. Counted once per pair, at the down. Feeds the
    /// menu-bar counter (phase 4).
    public private(set) var suppressedPairCount = 0

    public init(thresholdNanos: UInt64, debouncedButtons: Set<DebouncedButton>) {
        self.thresholdNanos = thresholdNanos
        self.states = Array(repeating: ButtonState(), count: DebounceEngine.maxButtons)
        var flags = [Bool](repeating: false, count: DebounceEngine.maxButtons)
        for index in 0..<DebounceEngine.maxButtons {
            flags[index] = debouncedButtons.contains(DebounceEngine.group(forButtonIndex: index))
        }
        self.debounced = flags
    }

    /// Maps a raw CGEvent button index onto the configuration groups.
    public static func group(forButtonIndex index: Int) -> DebouncedButton {
        switch index {
        case 0:
            return .left
        case 1:
            return .right
        default:
            return .other
        }
    }

    /// The decision function. Call for every mouse-button event, in arrival
    /// order, with a monotonic nanosecond timestamp.
    public mutating func decide(
        button: Int,
        isDown: Bool,
        timestampNanos now: UInt64
    ) -> DebounceDecision {
        // Out-of-range or not-configured buttons are never touched — no state
        // is kept for them at all.
        guard button >= 0, button < DebounceEngine.maxButtons, debounced[button] else {
            return .pass
        }

        if isDown {
            // Chatter test: gap from the last PASSED up on this button.
            // (`now >= lastUp` is defensive: the clock is monotonic and all
            // events arrive on one thread, so it cannot be false — but a
            // UInt64 underflow here would crash the event tap, so never risk
            // it.)
            if let lastUp = states[button].lastUpNanos,
               now >= lastUp,
               now - lastUp < thresholdNanos {
                states[button].suppressUpArmedAtNanos = now
                suppressedPairCount += 1
                return .suppress(.chatterDown(gapNanos: now - lastUp))
            }
            // A real press. Clear any stale trap (can only be set if an up
            // went missing entirely, but never leave one armed).
            states[button].suppressUpArmedAtNanos = nil
            return .pass
        } else {
            if let armedAt = states[button].suppressUpArmedAtNanos {
                states[button].suppressUpArmedAtNanos = nil
                if now >= armedAt, now - armedAt <= thresholdNanos {
                    // The bounce cycle completing — swallow it (§3.3: the
                    // pair, never just the down).
                    return .suppress(.pairedUp)
                }
                // The up arrived far too late to be the bounce's own cycle:
                // the suppressed down was a held press (press-side bounce,
                // then a hold/drag). This is the user's REAL release — fall
                // through and pass it, making it the new reference up.
            }
            states[button].lastUpNanos = now
            return .pass
        }
    }
}
