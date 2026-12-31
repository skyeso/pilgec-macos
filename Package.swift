// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Pilgec",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "PilgecCore", targets: ["PilgecCore"]),
        .executable(name: "Pilgec", targets: ["Pilgec"]),
        .executable(name: "PilgecTests", targets: ["PilgecTests"])
    ],
    targets: [
        .target(
            name: "PilgecCore",
            path: "Sources/PilgecCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Foundation")
            ]
        ),
        .target(name: "ChargeReader"),
        .executableTarget(
            name: "Pilgec",
            dependencies: ["PilgecCore", "ChargeReader"],
            path: "Sources/PilgecApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .executableTarget(
            name: "PilgecTests",
            dependencies: ["PilgecCore"],
            path: "Sources/PilgecTests"
        ),
        .testTarget(
            name: "MenuBarTests",
            dependencies: ["Pilgec", "PilgecCore"]
        )
    ]
)
