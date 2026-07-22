# ClickGuard — macOS Mouse Click Debouncer (Build Spec for Claude Code)
> My mouse's left button has developed **switch chatter**: one physical press registers as two
> clicks. This tool intercepts mouse events at the system level and swallows the spurious second
> click, so a dying mouse behaves like a healthy one.
>
> This document is the authoritative spec. **Build strictly phase by phase. After each phase, STOP,
> report what to verify, and wait for my "ok next".** Several checks require me to physically click
> a real mouse — you cannot verify those yourself, so hand me a checklist instead of asserting it
> works.
---
## 0. Product summary
| | |
|---|---|
| **Name** | ClickGuard |
| **Platform** | macOS 13+ (Apple Silicon, M3 Pro) |
| **Type** | Phases 0–3: command-line tool. Phase 4+: menu-bar agent app. |
| **Core mechanism** | `CGEvent.tapCreate` event tap that suppresses mouse-down/up pairs arriving faster than a configurable threshold |
| **Why not just buy software** | The only shipping macOS tool with debounce is BetterMouse (paid, closed source). The open-source mouse utilities (LinearMouse, MOS, Mac Mouse Fix) do **not** implement debounce — Mac Mouse Fix has an open unresolved issue requesting exactly this. So: build it. |
Secondary goal: this is my first real Swift systems project. Prefer clear, well-commented code over
clever code, and explain the macOS-specific APIs as you go.
---
## 1. Tech stack & hard constraints
- **Language:** Swift, latest stable.
- **Frameworks:** CoreGraphics (event taps), ApplicationServices (`AXIsProcessTrustedWithOptions`),
  Foundation. AppKit only from Phase 4. **No third-party dependencies.**
- **Build:** Swift Package Manager executable target for Phases 0–3 (fast iteration, `swift run`).
  Convert to / wrap in an Xcode app target at Phase 4.
- **Deployment target:** macOS 13.0.
- **⚠️ App Sandbox must be OFF.** CGEventTap requires Accessibility permission and cannot work in a
  sandboxed App Store app. This tool is for local personal use only — no App Store, no notarization.
- **Signing:** "Sign to Run Locally" / ad-hoc is fine.
State the exact Swift/Xcode versions you scaffold with in the README.
---
## 2. Target architecture
```
ClickGuard/
├── Package.swift
├── Sources/ClickGuard/
│   ├── main.swift              // entry: permission check, parse args, start tap, run loop
│   ├── EventTapController.swift// creates/enables the tap, owns the CFMachPort, re-enable logic
│   ├── DebounceEngine.swift    // ALL the decision logic — pure, testable, no CoreGraphics types
│   ├── ButtonState.swift       // per-button state: lastUpTime, suppressNextUp flag
│   └── Config.swift            // threshold ms, which buttons, verbose logging
└── Tests/ClickGuardTests/
    └── DebounceEngineTests.swift
```
**Design rule:** `DebounceEngine` must be **pure logic** — it takes `(button, isDown, timestampNanos)`
and returns `.pass` or `.suppress`. No `CGEvent` types inside it. This is the one part you *can*
unit-test without a physical mouse, so it must be isolated and it must have tests.
---
## 3. Key technical notes — read before coding
These are the parts that are easy to get wrong. Most of the bugs in this project will come from
sections 3.3 and 3.5.
### 3.1 Creating the tap
```swift
let mask: CGEventMask =
    (1 << CGEventType.leftMouseDown.rawValue)  |
    (1 << CGEventType.leftMouseUp.rawValue)    |
    (1 << CGEventType.rightMouseDown.rawValue) |
    (1 << CGEventType.rightMouseUp.rawValue)   |
    (1 << CGEventType.otherMouseDown.rawValue) |
    (1 << CGEventType.otherMouseUp.rawValue)
```
- `tap: .cgSessionEventTap`
- `place: .headInsertEventTap`
- **`options: .defaultTap`** — this is mandatory. `.listenOnly` cannot suppress events, and using it
  is the #1 reason "my tap runs but nothing gets blocked."
- Return `nil` from the callback to **suppress**; return `Unmanaged.passUnretained(event)` to pass through.
### 3.2 The callback cannot capture context
`CGEventTapCallBack` is a C function pointer, so the Swift closure **must not capture anything**.
Pass a reference to the controller through the `userInfo:` parameter as an
`UnsafeMutableRawPointer` and unwrap it inside the callback with `Unmanaged<...>.fromOpaque`.
Do not try to reference `self` directly — it will not compile, and working around it with a global
is worse than doing it properly.
### 3.3 ⚠️ Suppress the PAIR, not just the down
This is the single most important design point.
Chatter looks like: `down · up · [tiny gap] · down · up`. If you suppress only the spurious
`mouseDown` and let its `mouseUp` through, applications receive an unbalanced up-without-down and
misbehave (stuck selections, dropped drags, weird text-field behaviour).
Correct algorithm, tracked **per button**:
- On **mouseDown**: if `now - lastUpTime[button] < threshold` → this is chatter →
  **suppress**, and set `suppressNextUp[button] = true`.
  Otherwise → pass through, and clear `suppressNextUp[button]`.
- On **mouseUp**: if `suppressNextUp[button]` is true → **suppress** it and clear the flag.
  Otherwise → pass through, and set `lastUpTime[button] = now`.
Note the interval measured is **last up → next down**, not down → down. That gap is what collapses
to near-zero during chatter, and it's what cleanly separates chatter from a genuine double-click.
### 3.4 Timing source
Do **not** use `CGEvent.timestamp` naively — it's mach absolute time, and on Apple Silicon the mach
timebase is not 1:1 with nanoseconds, so treating it as nanoseconds gives wrong intervals (this bug
"works" on Intel and silently breaks on M-series).
Use `DispatchTime.now().uptimeNanoseconds` (monotonic, genuinely nanoseconds) inside the callback.
If you prefer `CGEvent.timestamp`, you must convert via `mach_timebase_info` — pick one, and say
which you chose and why.
### 3.5 ⚠️ The system will disable your tap — handle it
If the callback is slow or the system decides to, macOS disables the tap and delivers
`.tapDisabledByTimeout` or `.tapDisabledByUserInput`. If unhandled, ClickGuard silently stops
working with no error. Handle both event types at the very top of the callback:
```swift
if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
    CGEvent.tapEnable(tap: <the tap>, enable: true)
    return Unmanaged.passUnretained(event)
}
```
The tap's `CFMachPort` therefore has to be reachable from the callback (via the same `userInfo`
pointer as in 3.2). Log every re-enable so we can tell if it's happening often.
Keep the callback **fast** — comparison and arithmetic only. No logging to disk, no allocations, no
locks in the hot path. Slow callbacks are what trigger the timeout in the first place.
### 3.6 Button identification
Left/right have dedicated event types. For `.otherMouseDown/.otherMouseUp`, read the button index
with `event.getIntegerValueField(.mouseEventButtonNumber)`. Key per-button state on a normalized
button index so the same logic serves all buttons.
### 3.7 Accessibility permission
Required. On launch, check with `AXIsProcessTrustedWithOptions` using
`kAXTrustedCheckOptionPrompt: true` so macOS shows the prompt. If not trusted, print a clear message
telling me exactly where to go (System Settings → Privacy & Security → Accessibility) and exit
cleanly rather than failing obscurely.
> **Note for CLI phases:** when run from Terminal, the permission attaches to **Terminal.app**, not
> to the binary. Put this in the README — it confuses everyone the first time.
### 3.8 Threshold defaults
- Default: **50 ms**.
- Genuine double-clicks have an up→down gap of roughly 100–400 ms, so 50 ms has comfortable margin.
- Chatter is typically under 30 ms.
- Make it configurable (`--threshold 50`). Do not hardcode.
---
## 4. Phased build plan
### Phase 0 — Scaffold
SPM executable, builds and runs, prints version + parsed config. Accessibility check wired in with
a clear message when not yet granted.
- **Verify (me):** `swift run` works; running without permission prints useful instructions.
### Phase 1 — Observe only (NO suppression) ⭐
Create the tap with `.defaultTap` but **pass every event through unchanged**. Log each mouse
down/up: button, direction, and **milliseconds since the previous event on that button**.
- Purpose: this measures *my actual chatter*. I'll click normally for a minute and we'll see the
  real distribution — genuine clicks vs chatter — and pick a threshold from data instead of guessing.
- **Verify (me — physical):** I click around and paste you the log. Together we identify the chatter
  interval and confirm 50 ms (or whatever the data says) is the right default.
### Phase 2 — Debounce logic + unit tests
Implement `DebounceEngine` per §3.3 with the pair-suppression rule. Write unit tests covering:
normal single click; chatter (down/up/down/up with a 10 ms gap); genuine double-click at 200 ms;
drag (down, long hold, up); interleaved buttons; threshold boundary exactly at the limit.
- **Verify (you):** run the test suite yourself and report results. This phase you *can* fully verify.
### Phase 3 — Wire engine to tap + robustness
Connect the engine to the live tap so suppression actually happens. Add tap re-enable handling
(§3.5). Log every suppressed event with its interval. Add `--verbose` and `--threshold`.
- **Verify (me — physical):** click on desktop icons / in Finder / in a text field and confirm
  single clicks stay single, genuine double-clicks still open things, and drag-select still works.
  Give me a short checklist covering exactly those four cases.
### Phase 4 — Menu bar app
Wrap in an Xcode app target, `LSUIElement = YES` (no Dock icon). Menu bar item showing:
enable/disable toggle, threshold control, count of suppressed clicks this session, Quit.
- **Verify (me):** toggle off → chatter returns; toggle on → gone. Counter increments.
### Phase 5 — Start at login
LaunchAgent plist in `~/Library/LaunchAgents/`, plus a menu item to install/uninstall it.
- **Verify (me):** reboot, chatter is still suppressed without me launching anything.
---
## 5. NON-GOALS (do not build)
- ❌ Pointer speed / acceleration / scroll customization (that's LinearMouse's job — I'll use it alongside).
- ❌ Button remapping, gestures, per-app profiles.
- ❌ Keyboard debounce.
- ❌ Sandboxing, notarization, App Store packaging.
- ❌ Auto-tuning the threshold, ML, statistics UI beyond a simple counter.
- ❌ Preferences window (the menu bar item is enough).
If something here seems necessary, note it in the README as a "later candidate" and move on.
---
## 6. Definition of done
1. Single physical clicks register as exactly one click, consistently, on the affected button.
2. Genuine double-clicks still work (opening files in Finder, word selection in text).
3. Click-and-drag still works (drag-select, moving files, dragging in Premiere).
4. Tap survives a full workday — re-enables itself if macOS disables it.
5. Menu bar toggle works; starts automatically at login.
6. `DebounceEngine` has passing unit tests for the cases in Phase 2.
---
## 7. How to work with me
- Phase by phase. Compile and run after each; give me the verification steps; **wait**.
- **Run what you can yourself** — builds, unit tests, static checks. Only hand me the steps that
  genuinely need a physical mouse (all the "click and see" checks).
- When there's a real fork (timing source, session vs HID tap level, CLI vs app structure), **decide,
  implement, and tell me what you chose and why.** Don't ask me to arbitrate low-level API choices.
- Keep a `README.md`: versions, build/run instructions, the Terminal-permission gotcha (§3.7),
  current phase, and any later-candidate notes.
- Comment the CoreGraphics parts more heavily than you normally would — I'm learning this API.
---
## 8. Known risk areas — flag early if they bite
1. **Tap silently not suppressing** → almost always `.listenOnly` instead of `.defaultTap`, or
   Accessibility permission granted to the wrong binary (§3.7).
2. **Wrong intervals on Apple Silicon** → mach timebase assumption (§3.4). If Phase 1's logged
   intervals look implausible (e.g. 40× too large), this is why.
3. **Apps behaving oddly after suppression** → unbalanced down/up; re-read §3.3.
4. **Tap dies after a while** → missing `.tapDisabledByTimeout` handling (§3.5).
5. **Games / raw-HID apps unaffected** → expected. Event taps don't intercept raw HID input. Note it
   in the README rather than trying to fix it.
6. **Secure input fields** → taps may not see events during secure input (password fields). Also
   expected; document, don't fight.
