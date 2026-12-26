// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Mithra",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "Mithra", targets: ["Mithra"]),
    ],
    dependencies: [
        // CoreML helpers, crypto
    ],
    targets: [
        .target(
            name: "Mithra",
            path: "Mithra/Sources",
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .enableExperimentalFeature("StrictConcurrency")
            ]
        ),
        .testTarget(
            name: "MithraTests",
            dependencies: ["Mithra"],
            path: "MithraTests"
        ),
    ]
)
