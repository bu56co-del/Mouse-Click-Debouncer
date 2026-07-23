# ClickGuard

A tiny macOS utility that fixes a mouse whose left button **chatters** — a worn
switch registering one physical click as two. ClickGuard intercepts mouse
events system-wide with a CoreGraphics event tap and swallows down/up pairs
that arrive faster than any human can click, so a dying mouse behaves like a
healthy one.

## Who is this for?

**You, if your mouse has started registering one click as two** — files open
when you meant to select them, text selections collapse, drags drop. That is
*switch chatter*: the button's worn micro-switch electrically bounces, and no
macOS setting fixes it. ClickGuard sits between the mouse and your apps and
swallows the bounce, so the mouse feels healthy again while you decide
whether to repair or replace it.

A good fit if you:

- run **macOS 13 or newer** (Apple Silicon or Intel);
- can paste **four terminal commands** to build it from source (~2 minutes,
  no developer account needed — just Xcode or its Command Line Tools);
- want something **free, open, dependency-free and tiny** that does exactly
  one job, with the threshold tunable from a menu-bar icon.

Not a fit if you:

- need chatter fixed **inside games or other raw-HID software** — event taps
  live in the window-server stream, which such apps bypass;
- want keyboard debouncing, button remapping, or pointer tuning (pair
  ClickGuard with LinearMouse or friends for those);
- expect a signed, notarized, App-Store-style download — a click debouncer
  needs the Accessibility permission and an unsandboxed event tap, so you
  build it yourself and trust your own build.

For context: the open-source mouse utilities (LinearMouse, MOS, Mac Mouse
Fix) don't do debouncing, and the one shipping tool that does (BetterMouse)
is paid and closed-source. That gap is why ClickGuard exists.

## Install

Grab the latest [release](../../releases) (source; a built `ClickGuard.app`
zip is attached for reference), or build from source — recommended, since
macOS quarantines downloaded unsigned apps but trusts what you build:

```sh
git clone https://github.com/bu56co-del/Mouse-Click-Debouncer.git
cd Mouse-Click-Debouncer
./Scripts/make-app.sh
mv dist/ClickGuard.app /Applications/ && open /Applications/ClickGuard.app
```

Grant Accessibility when prompted, and optionally tick **Start at Login** in
the menu. Done.

(If you do use the downloaded zip instead: right-click → Open the first
time to pass Gatekeeper, and grant it its own Accessibility permission.)

The original phased build plan is [SPEC.md](SPEC.md).

## Status

All phases complete and verified in live use on the target mouse; the
threshold default comes from a measured chatter distribution, and the
codebase has been through a full security + bug audit (nine fixes applied,
see the PR history).

- [x] **Phase 0 — Scaffold**: SPM executable, config parsing, Accessibility check
- [x] **Phase 1 — Observe only**: interval logging (lives on as `--observe`)
- [x] **Phase 2 — DebounceEngine**: pure pair-suppression logic; 44 unit tests
- [x] **Phase 3 — Live suppression**: engine wired to the tap, robustness
- [x] **Phase 4 — Menu-bar app**: toggle, threshold, counter, Quit
- [x] **Phase 5 — Start at login**: LaunchAgent install/remove from the menu

## Toolchain & versions

- **Scaffolded and CI-verified with:** Apple **Swift 6.1.2**
  (swiftlang-6.1.2.1.2) / **Xcode 16.4** (build 16F6) on GitHub's `macos-15`
  arm64 runner — the authoritative full-macOS build. A secondary Linux job
  (official `swift:6.1` container) builds and tests the pure logic.
- **Package manifest:** `swift-tools-version: 5.9`, so anything from Swift 5.9
  / Xcode 15 up builds it (or the matching Command Line Tools).
- **Deployment target:** macOS 13.0 (Apple Silicon and Intel; developed for an
  M3 Pro).
- **Dependencies:** none, by design. No Xcode project either — the app bundle
  is assembled from the SwiftPM build by `Scripts/make-app.sh`.

## The menu-bar app (the thing you'll actually use)

```sh
./Scripts/make-app.sh          # builds dist/ClickGuard.app (release, ad-hoc signed)
mv dist/ClickGuard.app /Applications/
open /Applications/ClickGuard.app
```

A mouse icon appears in the menu bar:

- **Enabled** — master switch. Off = the tap is disabled, every event passes
  untouched (chatter comes back). On = suppression resumes.
- **Threshold** — presets 20–120 ms plus **Custom…** (any value 1–1000 ms via
  a small dialog), applied live and remembered (UserDefaults) across
  launches. Data note for this mouse: chatter tops out ~65 ms and the fastest
  genuine double-click measured ~156 ms — thresholds of 150+ will start
  eating real double-clicks.
- **Suppressed this session: N** — the chatter-pair counter.
- **Start at Login** — writes/removes
  `~/Library/LaunchAgents/local.clickguard.plist` (see Phase 5 notes below).
- **Quit.**

On first launch macOS shows the Accessibility prompt; grant **ClickGuard**
(the app is its own entry now — this is *not* the Terminal entry the CLI
uses). No relaunch needed: the app polls and starts the tap the moment
access is granted.

launchd runs redirect the suppression log to `~/Library/Logs/ClickGuard.log`
(`tail -f` it to watch ClickGuard work).

## The command-line tool (measurement & debugging)

```sh
swift build            # compile
swift test             # 44 unit tests, no mouse needed

# Live debouncing in the terminal (Ctrl-C stops and prints a summary):
swift build && ./.build/debug/ClickGuard

# Measure the mouse's actual chatter distribution (Phase 1 mode — nothing
# is suppressed, every event is logged with its interval):
./.build/debug/ClickGuard --observe | tee -i ~/clickguard-observe.log
```

| Option | Default | Meaning |
|---|---|---|
| `--threshold <ms>` | `80` | Up→down gap below which a down + its up are swallowed (1–1000) |
| `--buttons <list>` | `left` | Comma-separated: `left`, `right`, `other`, or `all` |
| `--observe` | off | Observe-only: suppress nothing, log everything with intervals |
| `-v`, `--verbose` | off | Also log events that pass through |
| `--version` / `--help` | | Print version / usage and exit |

Log format: elapsed seconds, button, direction, gap since the previous event
on that button. On a **DOWN** line the gap is the up→down interval — the
chatter discriminator (chatter < ~30 ms, genuine double-clicks ~100–400 ms).
In observe mode, gaps the threshold would catch are marked `<-- FAST`; in
suppress mode, swallowed events are logged with their measured gap:

```
[    7.112] left     UP        110.8 ms
[    7.119] left     DOWN  SUPPRESSED chatter down (gap 7.4 ms < 80 ms)
[    7.171] left     UP    SUPPRESSED matching up (keeps the down/up pair balanced)
```

## ⚠️ Accessibility permission — read this once

ClickGuard needs the **Accessibility** permission to observe and suppress
mouse events (System Settings → Privacy & Security → Accessibility). Which
entry needs enabling depends on how you run it:

- **CLI from a terminal:** macOS attributes the permission to the *terminal
  app* (Terminal.app, iTerm2, …), not to the ClickGuard binary. Granting it
  to Terminal covers every rebuild. This surprises everyone once.
- **ClickGuard.app:** the app is its own responsible process and gets its own
  entry. Grant it once; rebuilding the app re-uses the ad-hoc identity, but
  if the entry ever goes stale (toggle shows granted, tap still fails),
  toggle it off/on or remove and re-add it.

## Phase 5 — start at login, details

"Start at Login" writes `~/Library/LaunchAgents/local.clickguard.plist`
pointing at the running app's binary, with `RunAtLoad` and stdout/stderr
redirected to `~/Library/Logs/ClickGuard.log`. Install/uninstall only touch
the plist file — deliberately no immediate `launchctl bootstrap`/`bootout`
(bootstrap would spawn a duplicate instance on the spot; bootout would kill a
launchd-started app from under you). The change simply takes effect at the
next login.

Consequences:

- Install from the app's **final location** (e.g. `/Applications`) — moving
  ClickGuard.app afterwards orphans the plist; toggle Start at Login off/on
  from the new location to fix it.
- To stop it *immediately* without logging out:
  `launchctl bootout gui/$UID/local.clickguard` (or just Quit from the menu).
- A duplicate-instance guard makes whichever copy launches second quit
  itself, so login item + manual launch never yields two menu icons.

## Design decisions

- **Threshold default = 80 ms, from measured data (Phase 1, 2026-07-22):**
  the failing mouse's bounces spanned **6.7–64.8 ms** (21 chatter events in
  ~65 clicks — a third of them above the spec's provisional 50 ms), while its
  genuine double-clicks never dipped below **155 ms**. 80 sits in the empty
  band with margin on both sides. The chatter signature in the data: a
  "click" held for only 13–29 ms followed by a re-down within ~65 ms — plus
  one genuine double-bounce (two spurious cycles off one press), which the
  measure-from-last-passed-up rule catches.
- **Suppress the pair, never just the down (SPEC §3.3):** a suppressed
  chatter-down arms a flag that swallows its matching up too — apps must
  never see an unbalanced up-without-down. The reference point for the
  up→down gap is the last up that *passed*; suppressed ups don't move it, so
  multi-bounce bursts within the threshold of the real up are all caught.
  Boundary semantics: gap `< threshold` suppresses, gap `== threshold`
  passes. The swallow-the-up trap is **time-bounded** (audit refinement of
  the spec's unconditional flag): an up arriving more than `threshold` after
  its suppressed down is a *real release* — the Phase 1 data showed
  press-side bounces held for 449–1441 ms, and swallowing those releases
  would have killed drags and left stale state.
- **Pure engine (SPEC §2):** `DebounceEngine` sees `(button, isDown,
  timestampNanos)` and returns pass/suppress — no CoreGraphics types, no
  clock, no I/O. That is what makes the 44-test suite possible without a
  mouse.
- **Timing source (SPEC §3.4, revised in the audit):** the kernel's
  per-event `CGEvent.timestamp`, converted from mach absolute time to
  nanoseconds via `mach_timebase_info` (raw mach ticks are *not*
  nanoseconds on Apple Silicon — the classic trap). Kernel stamps are
  immune to callback-drain delays: stamping events at callback-run time
  (the pre-audit approach) would let any main-thread stall collapse a
  genuine up→down pair into apparent chatter. Synthetic events without a
  timestamp fall back to `DispatchTime` on the same uptime epoch.
- **Click-chain repair (audit finding):** macOS numbers click sequences
  (`clickCount`) *before* taps run, so deleting a bounce can't renumber the
  events after it — a genuine double-click following a suppressed bounce
  would reach apps as clicks 3 and 4 (paragraph-select, dead double-click
  handlers). `ClickChainRepairer` rewrites the click state of passed events
  to the numbering a healthy mouse would have produced.
- **Tap details (SPEC §3.1/§3.5):** `.cgSessionEventTap` at
  `.headInsertEventTap` with `.defaultTap` (a `.listenOnly` tap could never
  suppress). Only the six button events are tapped — no mouse-moves, no
  scrolls — keeping the callback far from the watchdog. `.tapDisabledBy*`
  pseudo-events re-enable the tap and are logged/counted; the menu toggle
  sets an intentional-disable flag so it doesn't fight the re-enabler.
- **SPM + bundling script instead of an Xcode project (Phase 4):** an app
  bundle is a directory layout plus Info.plist plus signature;
  `Scripts/make-app.sh` folds the SwiftPM release binary into
  `dist/ClickGuard.app` (LSUIElement, ad-hoc signed) and CI verifies it.
  One build system for CLI, app, tests, and CI.
- **App state:** threshold persists via UserDefaults; Enabled always starts
  on (a debouncer that silently stays off would defeat the point).
- **Logging from the callback:** fine at click rates (a few events/second,
  microseconds per stdout line); high-frequency streams are exactly what the
  tap mask excludes.

## Known limitations (by design — see SPEC.md §8)

- **A drag that starts on a bounced press loses its beginning.** When the
  switch bounces at the *start* of a press and you keep holding (a pattern in
  the measured data), apps saw the micro-click and never the re-down, so the
  drag itself doesn't register — ClickGuard now passes your real release
  (keeping state clean) but cannot resurrect the drag without delaying and
  re-posting events. Instant-decision debouncing can't fix this case;
  a repeatedly dropped drag is the switch telling you it's time for surgery
  or a new mouse.

- **Games / raw-HID apps:** event taps sit in the window-server event stream;
  software reading raw HID input bypasses them. Chatter may still appear there.
- **Secure input:** during secure text entry (password fields), the system may
  withhold events from taps. Debouncing can pause there; this is macOS policy.
- **App Sandbox is off, no notarization:** a sandboxed App Store app cannot use
  CGEvent taps. This tool is for local personal use; ad-hoc signing is fine.

## Repository layout

```
├── Package.swift                     SPM manifest: core library + 2 executables + tests
├── Sources/ClickGuardCore/
│   ├── Config.swift                  CLI/config parsing (pure, unit-tested)
│   ├── ButtonState.swift             per-button debounce state
│   ├── DebounceEngine.swift          ALL decision logic (pure, unit-tested)
│   ├── EventTapController.swift      the CGEvent tap: callback, re-enable, logging
│   └── Accessibility.swift           AXIsProcessTrusted wrapper
├── Sources/ClickGuard/main.swift     the CLI executable
├── Sources/ClickGuardApp/
│   ├── main.swift                    AppKit bootstrap (no Dock icon)
│   ├── AppDelegate.swift             status item, menu, permission polling
│   └── LoginItem.swift               LaunchAgent plist install/remove
├── Support/Info.plist                bundle metadata (LSUIElement etc.)
├── Scripts/make-app.sh               SwiftPM build → dist/ClickGuard.app
└── .github/workflows/ci.yml          macOS build+test+bundle & Linux logic tests
```

`#if os(macOS)` fences keep all decision logic platform-independent so it can
be developed and unit-tested from non-Mac environments (CI's Linux job, cloud
dev sessions); everything touching macOS system APIs is compiled — and
CI-verified — on macOS.

## Later candidates (deliberately not built — SPEC §5)

- `SMAppService.mainApp` as a modern replacement for the LaunchAgent plist
  (two API calls, shows up in System Settings → Login Items — but loses the
  log-file redirection).
- Button selection (left/right/other) in the menu-bar app; the CLI already
  has `--buttons`.
- An "observe mode" toggle in the menu for re-measuring without the CLI.
