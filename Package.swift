// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "S3Client",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "S3Core", targets: ["S3Core"]),
        .executable(name: "S3ClientApp", targets: ["S3ClientApp"]),
        .executable(name: "S3CoreTestsRunner", targets: ["S3CoreTestsRunner"])
    ],
    targets: [
        .target(
            name: "S3Core",
            path: "Sources/S3Core"
        ),
        .executableTarget(
            name: "S3ClientApp",
            dependencies: ["S3Core"],
            path: "Sources/S3ClientApp"
        ),
        .executableTarget(
            name: "S3CoreTestsRunner",
            dependencies: ["S3Core"],
            path: "Sources/S3CoreTestsRunner"
        )
    ],
    swiftLanguageModes: [.v5]
)
