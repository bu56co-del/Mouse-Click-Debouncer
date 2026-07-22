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

    /// Threshold choices offered in the menu. 50 is the spec default;
    /// 20–100 spans "tight" to "roomy" without ever reaching genuine
    /// double-click territory (~100–400 ms gaps).
    private let thresholdChoicesMs = [20, 30, 40, 50, 65, 80, 100]
    private let thresholdDefaultsKey = "thresholdMs"

    private var statusItem: NSStatusItem?
    private var controller: EventTapController?
    private var permissionTimer: Timer?

    // Menu items refreshed in menuWillOpen.
    private var statusLineItem: NSMenuItem!
    private var enabledMenuItem: NSMenuItem!
    private var thresholdMenuItem: NSMenuItem!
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
    /// manually launched one), the newcomer bows out. Two live taps would be
    /// harmless but confusing — and two menu-bar icons certainly are.
    private func terminateIfDuplicate() {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            return // bare binary during development — no bundle, no check
        }
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            print("Another ClickGuard instance is already running — quitting this one.")
            NSApp.terminate(nil)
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
            statusLineItem.title =
                "ClickGuard \(clickGuardVersion) — waiting for Accessibility permission…"
            enabledMenuItem.state = .off
            counterMenuItem.title = "Suppressed this session: 0"
        }

        let currentThreshold = controller?.thresholdMs ?? savedThresholdMs
        for item in thresholdMenuItem.submenu?.items ?? [] {
            item.state = ((item.representedObject as? Int) == currentThreshold) ? .on : .off
        }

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

    /// Starts the tap right away when trusted; otherwise prompts once and
    /// then quietly polls until the user grants access in System Settings —
    /// no relaunch needed, the tap starts the moment trust appears.
    private func startTapWhenPermitted() {
        if isAccessibilityTrusted() { // shows the system prompt if needed
            startTap()
            return
        }
        showPermissionAlert()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            guard let self, isAccessibilityTrusted(promptIfNeeded: false) else { return }
            self.permissionTimer?.invalidate()
            self.permissionTimer = nil
            self.startTap()
        }
    }

    private func startTap() {
        let config = Config(thresholdMs: savedThresholdMs)
        let controller = EventTapController(config: config)
        do {
            try controller.start()
            self.controller = controller
            print("ClickGuard menu-bar app: tap running at \(config.thresholdMs) ms.")
        } catch {
            let alert = NSAlert()
            alert.messageText = "ClickGuard could not start its event tap"
            alert.informativeText = "\(error)"
            alert.runModal()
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
