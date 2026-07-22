//  ButtonState.swift
//  ClickGuardCore
//
//  Per-button debounce state (spec §2 / §3.3). Pure data, no platform types.

/// What the DebounceEngine remembers about one physical mouse button.
struct ButtonState {
    /// Timestamp (monotonic nanoseconds) of the last mouse-up that was
    /// allowed through on this button. `nil` until the first passed up.
    ///
    /// Deliberately NOT updated by suppressed ups: the reference point for
    /// chatter detection is the last up an application actually saw.
    var lastUpNanos: UInt64?

    /// True while the next mouse-up on this button belongs to a suppressed
    /// mouse-down and must be swallowed too, keeping down/up pairs balanced
    /// as applications see them (spec §3.3 — the single most important rule).
    var suppressNextUp: Bool

    init(lastUpNanos: UInt64? = nil, suppressNextUp: Bool = false) {
        self.lastUpNanos = lastUpNanos
        self.suppressNextUp = suppressNextUp
    }
}
