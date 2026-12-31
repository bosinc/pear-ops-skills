// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PearOpsCredentialManager",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "PearOpsCredentialManager", targets: ["PearOpsCredentialManager"])
    ],
    targets: [
        .executableTarget(
            name: "PearOpsCredentialManager",
            path: "Sources/PearOpsCredentialManager"
        ),
        .testTarget(
            name: "PearOpsCredentialManagerTests",
            dependencies: ["PearOpsCredentialManager"],
            path: "Tests/PearOpsCredentialManagerTests"
        )
    ]
)
