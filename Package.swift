// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Lapidary",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "Packages/Core"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "3.1.0"),
    ],
    targets: [
        .executableTarget(
            name: "Lapidary",
            dependencies: [
                .product(name: "LapidaryCore", package: "Core"),
                "KeyboardShortcuts",
            ],
            path: "Lapidary",
            swiftSettings: [.defaultIsolation(MainActor.self)]
        )
    ],
    swiftLanguageModes: [.v6]
)
