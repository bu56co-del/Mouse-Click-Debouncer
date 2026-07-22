// swift-tools-version:5.9
//
// ClickGuard — a macOS mouse-click debouncer.
//
// Phases 0–3 build as a plain SwiftPM executable so we can iterate fast with
// `swift run` from a terminal. Phase 4 wraps this in an Xcode app target for
// the menu-bar UI.

import PackageDescription

let package = Package(
    name: "ClickGuard",
    platforms: [
        // The spec targets macOS 13+. (The CGEvent-tap APIs are far older,
        // but macOS 13 is what this tool is developed and tested against.)
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(
            name: "ClickGuard",
            path: "Sources/ClickGuard"
        ),
        // SwiftPM (5.5+) lets test targets depend directly on executable
        // targets, so the pure-logic parts (Config now, DebounceEngine in
        // Phase 2) are unit-testable without a separate library target.
        .testTarget(
            name: "ClickGuardTests",
            dependencies: ["ClickGuard"],
            path: "Tests/ClickGuardTests"
        ),
    ]
)
