// swift-tools-version: 6.0
import PackageDescription

// Feature modules. Each one depends ONLY on CheckupCore, never on another feature.
let features = [
    "DashboardFeature", "SystemInfoFeature", "ThermalFeature", "BenchmarkMemoryFeature",
    "StorageFeature", "PowerFeature", "NetworkFeature", "SoftwareFeature",
    "DiagnosticsFeature", "ShellFeature",
]

let swift5: [SwiftSetting] = [.swiftLanguageMode(.v5)]

var targets: [Target] = [
    .target(
        name: "CSensors",
        path: "Sources/CSensors",
        publicHeadersPath: "include",
        linkerSettings: [
            .linkedFramework("IOKit"),
            .linkedFramework("CoreFoundation"),
            .linkedLibrary("IOReport"),
        ]
    ),
    .target(
        name: "CheckupCore",
        dependencies: ["CSensors"],
        path: "Sources/CheckupCore",
        resources: [.copy("Resources")],
        swiftSettings: swift5
    ),
    .testTarget(
        name: "CheckupCoreTests",
        dependencies: ["CheckupCore"],
        path: "Tests/CheckupCoreTests",
        swiftSettings: swift5
    ),
    .executableTarget(
        name: "MacCheckup",
        dependencies: ["CheckupCore"] + features.map { Target.Dependency(stringLiteral: $0) },
        path: "Sources/MacCheckup",
        swiftSettings: swift5
    ),
]

for f in features {
    targets.append(.target(
        name: f,
        dependencies: ["CheckupCore"],
        path: "Sources/\(f)",
        resources: [.copy("Resources")],
        swiftSettings: swift5
    ))
    targets.append(.testTarget(
        name: "\(f)Tests",
        dependencies: [.target(name: f), "CheckupCore"],
        path: "Tests/\(f)Tests",
        swiftSettings: swift5
    ))
}

targets.append(.testTarget(
    name: "IntegrationTests",
    dependencies: ["CheckupCore"] + features.map { Target.Dependency(stringLiteral: $0) },
    path: "Tests/IntegrationTests",
    swiftSettings: swift5
))

let package = Package(
    name: "MacCheckup",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MacCheckup", targets: ["MacCheckup"]),
        .library(name: "CheckupCore", targets: ["CheckupCore"]),
    ],
    targets: targets
)
