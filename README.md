# ClickGuard

A tiny macOS utility that fixes a mouse whose left button **chatters** — a worn
switch registering one physical click as two. ClickGuard intercepts mouse
events system-wide with a CoreGraphics event tap and swallows down/up pairs
that arrive faster than any human can click, so a dying mouse behaves like a
healthy one.

The authoritative build plan is [SPEC.md](SPEC.md). Development happens
strictly phase by phase.

## Status

- [x] **Phase 0 — Scaffold**: SPM executable, config parsing, Accessibility check
- [x] **Phase 1 — Observe only**: tap that logs click intervals — *awaiting a
      physical observation session to pick the threshold from real data*
- [ ] **Phase 2 — DebounceEngine** + unit tests
- [ ] **Phase 3 — Live suppression** + robustness
- [ ] **Phase 4 — Menu-bar app**
- [ ] **Phase 5 — Start at login**

Nothing is suppressed yet: Phase 1 passes every event through unchanged and
only measures.

## Toolchain & versions

- **Scaffolded and CI-verified with:** Apple **Swift 6.1.2**
  (swiftlang-6.1.2.1.2) / **Xcode 16.4** (build 16F6) on GitHub's `macos-15`
  arm64 runner — the authoritative full-macOS build. A secondary Linux job
  (official `swift:6.1` container) builds and tests the pure logic.
- **Package manifest:** `swift-tools-version: 5.9`, so anything from Swift 5.9
  / Xcode 15 up builds it (or the matching Command Line Tools).
- **Deployment target:** macOS 13.0 (Apple Silicon and Intel; developed for an
  M3 Pro).
- **Dependencies:** none, by design.

## Build & run

```sh
swift build            # compile
swift test             # run unit tests (pure logic — no mouse needed)

# Run an observation session (phase 1) and keep a copy of the log:
swift build && ./.build/debug/ClickGuard | tee -i ~/clickguard-observe.log
```

(`swift run ClickGuard -- <options>` works too — note the `--` separating
SwiftPM's own arguments from ClickGuard's. Running the built binary directly
keeps the Ctrl-C behaviour cleanest; `tee -i` keeps writing the log through
Ctrl-C.)

| Option | Default | Meaning |
|---|---|---|
| `--threshold <ms>` | `50` | Up→down gap below which a click counts as chatter (1–1000). Phase 1 only *flags* such gaps in the log. |
| `--buttons <list>` | `left` | Comma-separated: `left`, `right`, `other`, or `all`. Phase 1 observes all buttons regardless. |
| `-v`, `--verbose` | off | Reserved for later phases; phase 1 logs everything anyway. |
| `--version` / `--help` | | Print version / usage and exit. |

## Running a Phase 1 observation session

1. Start ClickGuard (see above). Click around normally for a minute: a burst
   of ordinary single clicks on the chattering button, a few deliberate
   double-clicks, a few drags.
2. Watch the log. Every line is: elapsed seconds, button, direction, and the
   gap since the previous event *on that button*:

   ```
   [    5.123] left     DOWN        —      (first event on this button)
   [    5.234] left     UP        111.2 ms
   [    7.001] left     DOWN     1767.3 ms
   [    7.112] left     UP        110.8 ms
   [    7.119] left     DOWN        7.4 ms   <-- FAST: below the 50 ms threshold
   [    7.171] left     UP         51.6 ms
   ```

   On a **DOWN** line the gap is the up→down interval — the thing that
   separates chatter (typically < 30 ms) from genuine double-clicks
   (~100–400 ms). Lines marked `FAST` are what the configured threshold
   *would* suppress from Phase 3 on. On an **UP** line the gap is how long
   the button was held.
3. Press **Ctrl-C** — ClickGuard prints a per-button summary (event count,
   smallest gap before a DOWN, how many fell below the threshold).
4. Paste the log (or at least the FAST lines plus the summary) back into the
   build session so the threshold default can be confirmed from data.

If macOS ever disables the tap, ClickGuard re-enables it and logs
`!! event tap was disabled by …` — mention it if you see it.

## ⚠️ Accessibility permission — read this once

ClickGuard needs the **Accessibility** permission to observe and (from
Phase 3) suppress mouse events. On first run macOS shows a prompt; grant it
under **System Settings → Privacy & Security → Accessibility**, then run
ClickGuard again — the check does not wait, it prints instructions and exits.

**The gotcha:** when you launch ClickGuard from a terminal, macOS attributes
the permission to the **terminal app** (Terminal.app, iTerm2, …), *not* to the
ClickGuard binary. So the entry to enable in the Accessibility list is your
terminal. This surprises everyone once. Consequences:

- Granting it to Terminal covers every rebuild — no re-granting after
  `swift build`.
- If you switch terminal apps, the new one needs its own grant.
- The Phase 4 menu-bar app will be its own bundle and get its own entry.

## Design decisions so far

- **Timing source (SPEC §3.4):** `DispatchTime.now().uptimeNanoseconds` —
  monotonic and genuinely nanoseconds on every Mac. `CGEvent.timestamp` is
  mach absolute time, whose tick is *not* 1 ns on Apple Silicon; using it
  naively gives silently wrong intervals on exactly the machines this tool
  targets. One timestamp per event, taken once in the callback.
- **`.defaultTap` from Phase 1 (SPEC §3.1):** the tap is created as an active
  (modify-capable) tap even while observe-only, so the permission and plumbing
  Phase 3 relies on are proven early. `.listenOnly` could never suppress.
- **Tap re-enable handling already in Phase 1 (SPEC §3.5):** macOS can disable
  a tap (watchdog timeout, certain user input); unhandled, the tool keeps
  running but goes blind — which would silently corrupt an observation
  session. Handled at the top of the callback; every re-enable is logged.
- **Session tap, head insertion:** per-user session scope is all clicks need,
  and inserting at the head means ClickGuard sees events before other mouse
  utilities (e.g. LinearMouse) touch them.
- **Logging from the callback:** fine at click rates (a few events/second,
  microseconds per line to stdout). The "keep the callback fast" rule matters
  for high-frequency streams — which is why mouse-moves and scrolls are not
  in the tap mask at all.
- **Phase 1 observes all buttons** even though debouncing defaults to `left`:
  the observation phase exists to gather data, and healthy-button intervals
  make useful baselines.

## Known limitations (by design — see SPEC.md §8)

- **Games / raw-HID apps:** event taps sit in the window-server event stream;
  software reading raw HID input bypasses them. Chatter may still appear there.
- **Secure input:** during secure text entry (password fields), the system may
  withhold events from taps. Debouncing can pause there; this is macOS policy.
- **App Sandbox is off, no notarization:** a sandboxed App Store app cannot use
  CGEvent taps. This tool is for local personal use; ad-hoc signing is fine.

## Repository layout

```
├── Package.swift                 SPM manifest (executable + test target)
├── Sources/ClickGuard/
│   ├── main.swift                entry: args → permission check → start tap → run loop
│   ├── EventTapController.swift  the CGEvent tap: creation, callback, re-enable, logging
│   └── Config.swift              pure config parsing — platform-independent, unit-tested
├── Tests/ClickGuardTests/
│   └── ConfigTests.swift         parser tests (DebounceEngineTests arrive in Phase 2)
└── .github/workflows/ci.yml      macOS build+test (authoritative) & Linux logic tests
```

A note on the `#if os(macOS)` fences: all decision logic is kept
platform-independent so it can be developed and unit-tested from non-Mac
environments (including CI's Linux job and cloud dev sessions). Everything
that touches macOS system APIs stays inside the fences and is compiled — and
CI-verified — on macOS only.

## Later candidates

*(none yet — non-goals live in SPEC.md §5)*
