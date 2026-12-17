// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CodexMeter",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "CodexMeterCore", targets: ["CodexMeterCore"]),
        .executable(name: "CodexMeterApp", targets: ["CodexMeterApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/magrathean-uk/magrathean-telemetry.git", from: "0.2.2")
    ],
    targets: [
        .target(
            name: "CodexMeterCore"
        ),
        .executableTarget(
            name: "CodexMeterApp",
            dependencies: [
                "CodexMeterCore",
                .product(name: "MagratheanTelemetry", package: "magrathean-telemetry")
            ],
            exclude: ["AppIcon.icon"],
            resources: [
                .process("Assets.xcassets")
            ]
        ),
        .testTarget(
            name: "CodexMeterCoreTests",
            dependencies: ["CodexMeterCore"]
        ),
        .testTarget(
            name: "CodexMeterAppTests",
            dependencies: ["CodexMeterApp", "CodexMeterCore"]
        )
    ]
)
