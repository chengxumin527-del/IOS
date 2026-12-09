// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "APKParsing",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "APKParsing", targets: ["APKParsing"])
    ],
    targets: [
        .target(name: "APKParsing"),
        .testTarget(
            name: "APKParsingTests",
            dependencies: ["APKParsing"],
            exclude: ["Fixtures"]
        )
    ]
)
