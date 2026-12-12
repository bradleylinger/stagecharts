// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ChordProKit",
    platforms: [.macOS(.v13), .iOS(.v15)],
    products: [
        .library(name: "ChordProKit", targets: ["ChordProKit"]),
        .library(name: "StageMIDI", targets: ["StageMIDI"]),
        .library(name: "MixerKit", targets: ["MixerKit"]),
        .library(name: "PlanningCenterKit", targets: ["PlanningCenterKit"]),
        .library(name: "SwitcherKit", targets: ["SwitcherKit"]),
        .library(name: "MigrationKit", targets: ["MigrationKit"]),
        .library(name: "ProPresenterKit", targets: ["ProPresenterKit"]),
        .library(name: "AbletonLink", targets: ["AbletonLink"]),
        .executable(name: "chordpro", targets: ["chordpro"]),
        .executable(name: "stagecharts-mcp", targets: ["StageChartsMCP"]),
    ],
    targets: [
        .target(name: "ChordProKit"),
        .target(name: "StageMIDI"),
        .target(name: "MixerKit"),
        .target(name: "PlanningCenterKit", dependencies: ["ChordProKit"]),
        .target(name: "SwitcherKit"),
        .target(name: "MigrationKit", dependencies: ["ChordProKit"]),
        .target(name: "ProPresenterKit"),
        // Ableton Link (GPL-2.0-or-later, https://github.com/Ableton/link) through its C API, abl_link.
        .target(
            name: "AbletonLink",
            path: "Vendor/link",
            sources: ["extensions/abl_link/src/abl_link.cpp"],
            publicHeadersPath: "extensions/abl_link/include",
            cxxSettings: [
                .headerSearchPath("include"),
                .headerSearchPath("modules/asio-standalone/include"),
                .define("LINK_PLATFORM_MACOSX", to: "1"),
                .unsafeFlags(["-Wno-everything"]),
            ]
        ),
        .testTarget(name: "StageMIDITests", dependencies: ["StageMIDI"]),
        .testTarget(name: "MixerKitTests", dependencies: ["MixerKit"]),
        .testTarget(name: "PlanningCenterKitTests", dependencies: ["PlanningCenterKit", "ChordProKit"]),
        .testTarget(name: "ProPresenterKitTests", dependencies: ["ProPresenterKit"]),
        .testTarget(name: "MigrationKitTests", dependencies: ["MigrationKit", "ChordProKit"]),
        .testTarget(name: "SwitcherKitTests", dependencies: ["SwitcherKit"], resources: [.copy("Fixtures")]),
        .executableTarget(name: "chordpro", dependencies: ["ChordProKit"]),
        .executableTarget(name: "StageChartsMCP", dependencies: ["ChordProKit", "StageMIDI"]),
        .testTarget(name: "ChordProKitTests", dependencies: ["ChordProKit"]),
    ],
    cxxLanguageStandard: .cxx17
)
