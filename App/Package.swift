// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ShotReview",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "ShotReviewCore", targets: ["ShotReviewCore"]),
        .executable(name: "ShotReview", targets: ["ShotReview"]),
        .executable(name: "shotreview-mcp", targets: ["shotreview-mcp"]),
    ],
    targets: [
        .target(
            name: "ShotReviewCore"
        ),
        .executableTarget(
            name: "ShotReview",
            dependencies: ["ShotReviewCore"]
        ),
        .executableTarget(
            name: "shotreview-mcp",
            dependencies: ["ShotReviewCore"]
        ),
        .testTarget(
            name: "ShotReviewCoreTests",
            dependencies: ["ShotReviewCore"]
        ),
    ]
)
