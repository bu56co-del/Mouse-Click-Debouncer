//  LoginItem.swift
//  ClickGuardApp
//
//  Start-at-login via a launchd LaunchAgent (SPEC §4 Phase 5): a plist in
//  ~/Library/LaunchAgents that tells launchd to start ClickGuard.app's
//  binary at every login.
//
//  Both install and uninstall touch ONLY the plist file, no `launchctl`:
//   * install does not bootstrap the agent immediately — RunAtLoad would
//     launch a second instance on the spot (the duplicate guard would kill
//     it again, but why flicker). The agent takes effect at the next login,
//     while the current instance keeps running.
//   * uninstall does not boot the agent out — if THIS process was started by
//     launchd, bootout would kill it mid-menu-click. Removing the plist
//     means launchd simply forgets ClickGuard at the next login.
//
//  (macOS 13's SMAppService could replace this with two API calls, but the
//  plist route was specified, and it buys a persistent suppression log via
//  StandardOutPath — see logURL. Noted as a later candidate in the README.)

#if os(macOS)

import Foundation

enum LoginItem {
    /// launchd label and plist filename. "local." marks it as a personal,
    /// unsigned, not-distributed agent.
    static let label = "local.clickguard"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// launchd redirects the app's stdout/stderr here — which turns the
    /// suppression log lines into a persistent record. `tail -f` this file
    /// to watch ClickGuard work long after login.
    static var logURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/ClickGuard.log")
    }

    static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func install() throws {
        // Refuse from a bare `swift run` binary: the plist would point into
        // .build/, which breaks at the next `swift package clean` (and a
        // debug binary has its own TCC identity, so login would greet the
        // user with a permission alert). Start at Login is a bundled-app
        // feature.
        guard Bundle.main.bundleIdentifier != nil else {
            throw LoginItemError.notBundled
        }
        // The path of THIS running executable — inside ClickGuard.app when
        // properly installed. Moving the app afterwards orphans the plist;
        // toggling Start at Login off and on from the new location fixes it.
        guard let executable = Bundle.main.executablePath else {
            throw LoginItemError.noExecutablePath
        }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            "KeepAlive": false,
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path,
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0
        )
        try FileManager.default.createDirectory(
            at: plistURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        // ~/Library/Logs exists on effectively every account, but launchd
        // won't create it — make the log destination a certainty.
        try FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: plistURL)
        print("Login item installed: \(plistURL.path) → \(executable)")
    }

    static func uninstall() {
        try? FileManager.default.removeItem(at: plistURL)
        print("Login item removed: \(plistURL.path)")
    }
}

enum LoginItemError: Error, CustomStringConvertible {
    case noExecutablePath
    case notBundled

    var description: String {
        switch self {
        case .noExecutablePath:
            return "Could not determine the app's executable path."
        case .notBundled:
            return "Start at Login needs the installed ClickGuard.app "
                + "(build it with Scripts/make-app.sh and move it to "
                + "/Applications) — a bare development binary would break "
                + "at the next login."
        }
    }
}

#endif
