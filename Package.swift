// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Damper",
    platforms: [.macOS("15.0")],
    products: [
        .library(name: "DamperCore", targets: ["DamperCore"]),
        .executable(name: "damper", targets: ["DamperCLI"]),
        .executable(name: "DamperApp", targets: ["DamperApp"]),
        .executable(name: "damper-helper", targets: ["DamperHelper"]),
        .executable(name: "damper-spike", targets: ["DamperSpike"]),
        .executable(name: "damper-panel-spike", targets: ["DamperPanelSpike"]),
    ],
    targets: [
        .target(
            name: "CIOReport",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("CoreFoundation"),
                .linkedFramework("IOKit"),
            ]
        ),
        .target(
            name: "DamperCore",
            dependencies: ["CIOReport"],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("Security"),
                .linkedFramework("ServiceManagement"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "DamperCLI",
            dependencies: ["DamperCore"]
        ),
        .executableTarget(
            name: "DamperHelper",
            dependencies: ["DamperCore"],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "DamperApp",
            dependencies: ["DamperCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
            ]
        ),
        .executableTarget(
            name: "DamperSpike",
            dependencies: ["DamperCore"]
        ),
        .executableTarget(
            name: "DamperPanelSpike",
            dependencies: ["DamperCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("QuartzCore"),
            ]
        ),
        .testTarget(
            name: "DamperCoreTests",
            dependencies: ["DamperCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
