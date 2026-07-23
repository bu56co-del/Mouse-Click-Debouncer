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

    /// When non-nil: a chatter mouse-down was suppressed at this timestamp,
    /// and its matching mouse-up must be swallowed too — IF it arrives
    /// within the pairing window (the threshold), which every genuine bounce
    /// cycle does. An up arriving LATER means the suppressed down was
    /// actually a held press (a bounce on press followed by a hold/drag):
    /// that up is the user's real release and must pass.
    ///
    /// (This time-bound is a deliberate refinement of SPEC §3.3's
    /// unconditional flag — see the DebounceEngine header for the measured
    /// failure case that motivated it.)
    var suppressUpArmedAtNanos: UInt64?

    init(lastUpNanos: UInt64? = nil, suppressUpArmedAtNanos: UInt64? = nil) {
        self.lastUpNanos = lastUpNanos
        self.suppressUpArmedAtNanos = suppressUpArmedAtNanos
    }
}
