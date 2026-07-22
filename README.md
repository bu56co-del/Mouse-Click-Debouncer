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
- [ ] **Phase 1 — Observe only**: tap that logs click intervals, no suppression
- [ ] **Phase 2 — DebounceEngine** + unit tests
- [ ] **Phase 3 — Live suppression** + tap re-enable robustness
- [ ] **Phase 4 — Menu-bar app**
- [ ] **Phase 5 — Start at login**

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
swift run ClickGuard   # run with defaults (50 ms threshold, left button)

# with options — note the "--" separating swift run's own arguments
# from ClickGuard's:
swift run ClickGuard -- --threshold 40 --verbose
swift run ClickGuard -- --help
```

Options (Phase 0 parses these; they take real effect from Phases 1–3):

| Option | Default | Meaning |
|---|---|---|
| `--threshold <ms>` | `50` | Up→down gap below which a click is chatter (1–1000) |
| `--buttons <list>` | `left` | Comma-separated: `left`, `right`, `other`, or `all` |
| `-v`, `--verbose` | off | Log every mouse event, not just suppressed ones |
| `--version` / `--help` | | Print version / usage and exit |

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
│   ├── main.swift                entry: args → permission check → (Phase 1: tap + run loop)
│   └── Config.swift              pure config parsing — platform-independent, unit-tested
├── Tests/ClickGuardTests/
│   └── ConfigTests.swift         parser tests (DebounceEngineTests arrive in Phase 2)
└── .github/workflows/ci.yml      macOS build+test (authoritative) & Linux logic tests
```

A note on the `#if os(macOS)` fences in `main.swift`: all decision logic is
kept platform-independent so it can be developed and unit-tested from non-Mac
environments (including CI's Linux job and cloud dev sessions). Everything
that touches macOS system APIs stays inside the fences and is compiled — and
CI-verified — on macOS only.

## Later candidates

*(none yet — non-goals live in SPEC.md §5)*
