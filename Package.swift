// swift-tools-version:5.9
//
// ClickGuard — a macOS mouse-click debouncer.
//
// Layout since Phase 4:
//   ClickGuardCore  — library with everything shared: config parsing, the
//                     pure DebounceEngine, and the CGEvent tap controller.
//   ClickGuard      — the command-line tool (phases 0–3; still the best way
//                     to observe/measure and to test in a terminal).
//   ClickGuardApp   — the menu-bar app (phase 4+), assembled into a proper
//                     .app bundle by Scripts/make-app.sh.
//
// The split exists because two executables cannot share code that lives in
// an executable target; a library target is the SwiftPM way.

import PackageDescription

let package = Package(
    name: "ClickGuard",
    platforms: [
        // The spec targets macOS 13+. (The CGEvent-tap APIs are far older,
        // but macOS 13 is what this tool is developed and tested against.)
        .macOS(.v13)
    ],
    targets: [
        .target(
            name: "ClickGuardCore",
            path: "Sources/ClickGuardCore"
        ),
        .executableTarget(
            name: "ClickGuard",
            dependencies: ["ClickGuardCore"],
            path: "Sources/ClickGuard"
        ),
        .executableTarget(
            name: "ClickGuardApp",
            dependencies: ["ClickGuardCore"],
            path: "Sources/ClickGuardApp"
        ),
        .testTarget(
            name: "ClickGuardTests",
            dependencies: ["ClickGuardCore"],
            path: "Tests/ClickGuardTests"
        ),
    ]
)
