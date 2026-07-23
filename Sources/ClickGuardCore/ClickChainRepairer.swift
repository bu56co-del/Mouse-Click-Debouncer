//  ClickChainRepairer.swift
//  ClickGuardCore
//
//  Repairs the system click-sequence counter after suppressions.
//
//  macOS numbers consecutive clicks (the `mouseEventClickState` field,
//  surfaced to apps as NSEvent.clickCount) in the event-generation layer —
//  BEFORE session event taps run. Deleting a bounce at the tap therefore
//  cannot renumber the events that follow it: after one suppressed bounce, a
//  genuine double-click arriving within the system double-click interval
//  would reach apps counted as clicks 3 and 4 (paragraph-select instead of
//  word-select; `clickCount == 2` handlers never firing).
//
//  The repair: count how many downs were suppressed in the CURRENT click
//  chain (a chain restarts whenever a down arrives numbered 1), and rewrite
//  the click state of every event that passes by subtracting that count —
//  reproducing the numbering the system would have assigned had the bounce
//  never fired. Pure logic, unit-tested; the EventTapController applies the
//  returned value to the CGEvent.
struct ClickChainRepairer {

    private var suppressedInChain = [Int64](repeating: 0, count: DebounceEngine.maxButtons)

    /// Feed EVERY button event through this (suppressed ones too — they must
    /// be counted), with the engine's verdict. Returns the corrected click
    /// state to write onto the event before delivery, or nil when no rewrite
    /// is needed (including all suppressed events, which are never
    /// delivered).
    mutating func correctedClickState(
        button: Int,
        isDown: Bool,
        clickState: Int64,
        suppressed: Bool
    ) -> Int64? {
        guard button >= 0, button < DebounceEngine.maxButtons else { return nil }

        if isDown && clickState <= 1 {
            // The system started a fresh chain at this down; prior
            // suppressions no longer affect the numbering.
            suppressedInChain[button] = suppressed ? 1 : 0
            return nil
        }

        if suppressed {
            if isDown {
                suppressedInChain[button] += 1
            }
            return nil
        }

        let drop = suppressedInChain[button]
        guard drop > 0 else { return nil }
        return max(1, clickState - drop)
    }
}
