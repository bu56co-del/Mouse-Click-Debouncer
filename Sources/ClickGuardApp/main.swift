//  main.swift
//  ClickGuardApp (menu-bar app)
//
//  Manual AppKit bootstrap — no storyboard, no @main type, everything
//  visible in one place.
//
//  LSUIElement=YES in the bundle's Info.plist keeps ClickGuard out of the
//  Dock and the Cmd-Tab switcher when running as ClickGuard.app (built by
//  Scripts/make-app.sh); setActivationPolicy(.accessory) does the same when
//  running the bare binary during development (`swift run ClickGuardApp`).

#if os(macOS)

import AppKit

// Line-buffer stdout: under launchd it is redirected to
// ~/Library/Logs/ClickGuard.log, which stdio would otherwise fully buffer —
// making `tail -f` of the suppression log lag by kilobytes.
setvbuf(stdout, nil, _IOLBF, 0)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()

#else

print("ClickGuardApp is a macOS menu-bar app; nothing to run on this platform.")

#endif
