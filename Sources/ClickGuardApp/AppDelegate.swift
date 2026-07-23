//  AppDelegate.swift
//  ClickGuardApp
//
//  The whole menu-bar UI (SPEC §4 Phase 4): a status item with
//    * an Enabled toggle (tap on/off),
//    * a Threshold submenu (live, persisted via UserDefaults),
//    * the suppressed-pairs counter for this session,
//    * Start at Login (Phase 5, see LoginItem.swift),
//    * Quit.
//
//  The debouncing itself is the same EventTapController the CLI uses — the
//  app is only a lifecycle + UI shell around it.

#if os(macOS)

import AppKit
import ClickGuardCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    /// Threshold choices offered in the menu; anything else goes through
    /// "Custom…". 120 is the highest preset because this mouse's fastest
    /// GENUINE double-click measured ~156 ms — presets stay clear of it.
    private let thresholdChoicesMs = [20, 30, 40, 50, 65, 80, 100, 120]
    private let thresholdDefaultsKey = "thresholdMs"

    private var statusItem: NSStatusItem?
    private var controller: EventTapController?
    private var permissionTimer: Timer?

    // Menu items refreshed in menuWillOpen.
    private var statusLineItem: NSMenuItem!
    private var enabledMenuItem: NSMenuItem!
    private var thresholdMenuItem: NSMenuItem!
    private var customThresholdMenuItem: NSMenuItem!
    private var counterMenuItem: NSMenuItem!
    private var loginMenuItem: NSMenuItem!

    /// The persisted threshold. Falls back to the measured-data default of
    /// 80 when unset or out of range (UserDefaults returns 0 for missing
    /// integers).
    private var savedThresholdMs: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: thresholdDefaultsKey)
            return Config.thresholdRange.contains(value) ? value : 80
        }
        set { UserDefaults.standard.set(newValue, forKey: thresholdDefaultsKey) }
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminateIfDuplicate()
        buildStatusItem()
        startTapWhenPermitted()
    }

    /// If ClickGuard is already running (say, the login-item copy plus a
    /// manually launched one), exactly one instance must survive. The rule
    /// is asymmetric on purpose: an instance quits only when an OLDER
    /// instance exists (launch date, then pid as the tiebreak). A symmetric
    /// "quit if anyone else exists" could kill BOTH copies when two start
    /// simultaneously at login and each sees the other.
    private func terminateIfDuplicate() {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            return // bare binary during development — no bundle, no check
        }
        let me = NSRunningApplication.current
        let myDate = me.launchDate ?? .distantPast
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != me.processIdentifier }
        for other in others {
            let otherDate = other.launchDate ?? .distantPast
            if otherDate < myDate
                || (otherDate == myDate && other.processIdentifier < me.processIdentifier) {
                print("An older ClickGuard instance is already running — quitting this one.")
                NSApp.terminate(nil)
            }
        }
    }

    // MARK: - Status item & menu

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let image = NSImage(
                systemSymbolName: "computermouse.fill",
                accessibilityDescription: "ClickGuard"
            ) {
                button.image = image
            } else {
                button.title = "CG" // ancient-SF-Symbols fallback
            }
        }

        let menu = NSMenu()
        menu.delegate = self
        // Manual enablement: informational rows stay grey, actions stay live.
        menu.autoenablesItems = false

        statusLineItem = NSMenuItem(
            title: "ClickGuard \(clickGuardVersion) — starting…",
            action: nil, keyEquivalent: ""
        )
        statusLineItem.isEnabled = false
        menu.addItem(statusLineItem)
        menu.addItem(.separator())

        enabledMenuItem = NSMenuItem(
            title: "Enabled",
            action: #selector(toggleEnabled), keyEquivalent: ""
        )
        enabledMenuItem.target = self
        menu.addItem(enabledMenuItem)

        thresholdMenuItem = NSMenuItem(title: "Threshold", action: nil, keyEquivalent: "")
        let thresholdSubmenu = NSMenu()
        thresholdSubmenu.autoenablesItems = false
        for ms in thresholdChoicesMs {
            let choice = NSMenuItem(
                title: "\(ms) ms",
                action: #selector(selectThreshold(_:)), keyEquivalent: ""
            )
            choice.target = self
            choice.representedObject = ms
            thresholdSubmenu.addItem(choice)
        }
        thresholdSubmenu.addItem(.separator())
        customThresholdMenuItem = NSMenuItem(
            title: "Custom…",
            action: #selector(promptForCustomThreshold), keyEquivalent: ""
        )
        customThresholdMenuItem.target = self
        thresholdSubmenu.addItem(customThresholdMenuItem)
        thresholdMenuItem.submenu = thresholdSubmenu
        menu.addItem(thresholdMenuItem)

        counterMenuItem = NSMenuItem(
            title: "Suppressed this session: 0",
            action: nil, keyEquivalent: ""
        )
        counterMenuItem.isEnabled = false
        menu.addItem(counterMenuItem)
        menu.addItem(.separator())

        loginMenuItem = NSMenuItem(
            title: "Start at Login",
            action: #selector(toggleStartAtLogin), keyEquivalent: ""
        )
        loginMenuItem.target = self
        menu.addItem(loginMenuItem)
        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit ClickGuard",
            action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    /// Called by AppKit every time the menu is about to open — the cheap
    /// moment to refresh checkmarks and the counter.
    func menuWillOpen(_ menu: NSMenu) {
        refreshMenu()
    }

    private func refreshMenu() {
        if let controller {
            let state = controller.isEnabled ? "active" : "paused"
            statusLineItem.title =
                "ClickGuard \(clickGuardVersion) — \(state), \(controller.thresholdMs) ms"
            enabledMenuItem.state = controller.isEnabled ? .on : .off
            counterMenuItem.title = "Suppressed this session: \(controller.suppressedPairCount)"
        } else {
            // No tap yet. Tell the truth about WHY: permission missing, or
            // permission looks granted but tap creation failed (typically a
            // stale TCC grant after a rebuild) — the retry loop covers both.
            let trusted = isAccessibilityTrusted(promptIfNeeded: false)
            statusLineItem.title = trusted
                ? "ClickGuard \(clickGuardVersion) — tap not running (stale grant?), retrying…"
                : "ClickGuard \(clickGuardVersion) — waiting for Accessibility permission…"
            enabledMenuItem.state = .off
            counterMenuItem.title = "Suppressed this session: 0"
        }
        // The toggle is a real control only once the tap exists.
        enabledMenuItem.isEnabled = (controller != nil)

        let currentThreshold = controller?.thresholdMs ?? savedThresholdMs
        for item in thresholdMenuItem.submenu?.items ?? [] {
            item.state = ((item.representedObject as? Int) == currentThreshold) ? .on : .off
        }
        // A non-preset value lights up (and names) the Custom row instead.
        let isPreset = thresholdChoicesMs.contains(currentThreshold)
        customThresholdMenuItem.state = isPreset ? .off : .on
        customThresholdMenuItem.title = isPreset ? "Custom…" : "Custom: \(currentThreshold) ms…"

        loginMenuItem.state = LoginItem.isInstalled ? .on : .off
    }

    // MARK: - Actions

    @objc private func toggleEnabled() {
        guard let controller else { return }
        controller.setEnabled(!controller.isEnabled)
    }

    @objc private func selectThreshold(_ sender: NSMenuItem) {
        guard let ms = sender.representedObject as? Int else { return }
        savedThresholdMs = ms
        controller?.setThreshold(ms: ms)
    }

    /// "Custom…" in the Threshold submenu: one dialog, one number field —
    /// deliberately not a preferences window (SPEC §5 non-goal).
    @objc private func promptForCustomThreshold() {
        let alert = NSAlert()
        alert.messageText = "Custom threshold"
        alert.informativeText = """
            Whole milliseconds, \(Config.thresholdRange.lowerBound)–\(Config.thresholdRange.upperBound). \
            A mouse-down following a mouse-up on the same button faster than \
            this is swallowed as chatter.

            From this mouse's measurements: chatter runs up to ~65 ms, and the \
            fastest GENUINE double-click was ~156 ms — values of 150 or more \
            will start eating real double-clicks.
            """
        alert.addButton(withTitle: "Set")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = String(controller?.thresholdMs ?? savedThresholdMs)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let raw = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard let ms = Int(raw), Config.thresholdRange.contains(ms) else {
            let invalid = NSAlert()
            invalid.messageText = "Not a usable threshold"
            invalid.informativeText = "Enter a whole number of milliseconds between "
                + "\(Config.thresholdRange.lowerBound) and \(Config.thresholdRange.upperBound)."
            invalid.runModal()
            return
        }
        savedThresholdMs = ms
        controller?.setThreshold(ms: ms)
    }

    @objc private func toggleStartAtLogin() {
        if LoginItem.isInstalled {
            LoginItem.uninstall()
        } else {
            do {
                try LoginItem.install()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could not install the login item"
                alert.informativeText = "\(error)"
                alert.runModal()
            }
        }
    }

    // MARK: - Permission & tap startup

    /// True once the start-failure alert has been shown this run — the retry
    /// loop must not spawn a modal every two seconds.
    private var startFailureAlertShown = false

    /// Prompts for Accessibility if needed, tries to start the tap, and
    /// keeps a 2-second retry loop alive until the tap is actually running.
    /// The loop covers BOTH "permission not granted yet" and "permission
    /// looks granted but tap creation failed" (typically a stale TCC grant
    /// after a rebuild): fix either in System Settings and the tap starts
    /// moments later — no relaunch, ever.
    private func startTapWhenPermitted() {
        if !isAccessibilityTrusted() { // shows the system prompt if needed
            showPermissionAlert()
        }
        attemptTapStart()
        ensureRetryTimer()
    }

    /// One attempt: a no-op unless permission currently reads granted and no
    /// tap is running yet. Success kills the retry timer; failure leaves it
    /// ticking.
    private func attemptTapStart() {
        guard controller == nil, isAccessibilityTrusted(promptIfNeeded: false) else { return }
        let config = Config(thresholdMs: savedThresholdMs)
        let candidate = EventTapController(config: config)
        do {
            try candidate.start()
            controller = candidate
            permissionTimer?.invalidate()
            permissionTimer = nil
            print("ClickGuard menu-bar app: tap running at \(config.thresholdMs) ms.")
        } catch {
            if !startFailureAlertShown {
                startFailureAlertShown = true
                let alert = NSAlert()
                alert.messageText = "ClickGuard could not start its event tap"
                alert.informativeText = "\(error)\n\nClickGuard keeps retrying in the "
                    + "background and starts the moment the permission is fixed."
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    private func ensureRetryTimer() {
        guard controller == nil, permissionTimer == nil else { return }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.attemptTapStart()
        }
    }

    private func showPermissionAlert() {
        let alert = NSAlert()
        alert.messageText = "ClickGuard needs Accessibility access"
        alert.informativeText = """
            To swallow chatter clicks, ClickGuard must be allowed to observe and \
            modify mouse events.

            Enable ClickGuard under System Settings → Privacy & Security → \
            Accessibility. It starts working the moment access is granted — no \
            relaunch needed.
            """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            if let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
            ) {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

#endif
