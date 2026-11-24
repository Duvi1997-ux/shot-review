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
        // Layout tests for the app's own views (the window must not reflow when a name is long).
        .testTarget(
            name: "ShotReviewAppTests",
            dependencies: ["ShotReview", "ShotReviewCore"]
        ),
    ]
)
