// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TiffTokCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TiffTokCore", targets: ["TiffTokCore"]),
    ],
    targets: [
        .target(name: "TiffTokCore"),
        .testTarget(
            name: "TiffTokCoreTests",
            dependencies: ["TiffTokCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
