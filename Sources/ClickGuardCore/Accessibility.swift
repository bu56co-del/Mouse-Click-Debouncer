//  Accessibility.swift
//  ClickGuardCore
//
//  The Accessibility-permission check, shared by the CLI and the menu-bar
//  app. macOS-only: the AX* APIs live in ApplicationServices.

#if os(macOS)

import ApplicationServices

/// Checks whether this process may use Accessibility features — which is what
/// CGEvent taps that modify or suppress events require.
///
/// `AXIsProcessTrustedWithOptions` returns the *current* trust state
/// immediately. Passing `kAXTrustedCheckOptionPrompt = true` additionally
/// makes macOS show the standard "would like to control this computer using
/// accessibility features" dialog the first time this process asks — but the
/// function does NOT wait for the user's answer. So on a first run the flow
/// is: the prompt appears, we return false, the caller shows instructions,
/// the user grants access in System Settings and runs ClickGuard again (the
/// menu-bar app instead polls until granted).
///
/// Gotcha (also in the README): for a CLI started from a terminal, macOS
/// attributes the permission to the *terminal application* (Terminal.app,
/// iTerm2, …) — the "responsible process" — not to the ClickGuard binary.
/// The bundled menu-bar app is its own responsible process and gets its own
/// entry in the Accessibility list.
public func isAccessibilityTrusted(promptIfNeeded: Bool = true) -> Bool {
    // kAXTrustedCheckOptionPrompt is a C-level CFString constant, imported
    // into Swift as Unmanaged<CFString>. takeUnretainedValue() borrows it
    // without touching its retain count — correct for a constant that lives
    // for the whole process.
    let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    let options = [promptKey: promptIfNeeded] as CFDictionary
    return AXIsProcessTrustedWithOptions(options)
}

#endif
