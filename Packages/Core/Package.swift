// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Core",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "LapidaryCore", targets: ["LapidaryCore"]),
        .executable(name: "lapidary", targets: ["lapidary"]),
    ],
    targets: [
        .target(
            name: "LapidaryCore",
            // Embedded so the CLI and the app need no resource bundle next to the binary.
            resources: [
                .embedInCode("Resources/providers.json"),
                .embedInCode("Resources/model-policies.json"),
                .embedInCode("Resources/seed-presets.json"),
            ]
        ),
        .executableTarget(name: "lapidary", dependencies: ["LapidaryCore"]),
        .testTarget(
            name: "LapidaryCoreTests",
            dependencies: ["LapidaryCore"],
            resources: [.copy("Fixtures")]
        ),
        // Opt-in and costs real money: every test is gated on LAPIDARY_LIVE_EVAL=1.
        .testTarget(name: "LapidaryLiveEval", dependencies: ["LapidaryCore"]),
    ],
    swiftLanguageModes: [.v6]
)
