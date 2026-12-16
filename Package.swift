// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Clip3",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Clip3", targets: ["Clip3"])],
    targets: [
        .systemLibrary(name: "CSQLite", path: "Support/CSQLite"),
        .target(name: "Clip3Core", dependencies: ["CSQLite"], path: "Sources/Clip3Core"),
        .executableTarget(
            name: "Clip3", dependencies: ["Clip3Core"], path: "Sources/Clip3", resources: [.process("Resources")]),
        .testTarget(name: "Clip3CoreTests", dependencies: ["Clip3Core", "CSQLite"], path: "Tests/Clip3CoreTests"),
        .testTarget(
            name: "Clip3IntegrationTests", dependencies: ["Clip3", "Clip3Core"], path: "Tests/Clip3IntegrationTests"),
    ]
)
