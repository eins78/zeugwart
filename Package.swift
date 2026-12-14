// swift-tools-version: 6.2
// Settings per docs/design/language.md §6.1 (is.ars.zeugwart.LANG-001).
// Forbidden by name (docs/design/language.md §6.2): -Ounchecked, -enforce-exclusivity=unchecked|none, -no-warnings-as-errors,
// Swift 5 language mode, .defaultIsolation(MainActor), unsafeFlags.
import PackageDescription

let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),                 // compile-time data-race safety
    .strictMemorySafety(),                   // SE-0458: every unsafe construct needs `unsafe`
    .treatAllWarnings(as: .error),           // SE-0443: the marks are errors, not noise
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),   // SE-0461
]

let package = Package(
    name: "zeugwart",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-system", from: "1.5.0"),   // FilePath, Errno only
    ],
    targets: [
        // The ONLY module allowed to contain `unsafe`: Darwin calls (openat, fstat, renameat,
        // getsockopt), ServiceManagement, later EventKit and SecCode. Gate 1 enforces it.
        .target(
            name: "ZeugwartSys",
            dependencies: [.product(name: "SystemPackage", package: "swift-system")],
            swiftSettings: strict
        ),
        // Protocol, client table, path rules, audit, server, mirror. No unsafe, no path-string file API.
        .target(
            name: "ZeugwartCore",
            dependencies: ["ZeugwartSys"],
            swiftSettings: strict
        ),
        .executableTarget(
            name: "zeugwart",
            dependencies: ["ZeugwartCore"],
            swiftSettings: strict
        ),
        .executableTarget(
            name: "zeugwart-cli",
            dependencies: ["ZeugwartCore"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "ZeugwartTests",
            dependencies: ["ZeugwartCore"],
            swiftSettings: strict
        ),
    ]
)
