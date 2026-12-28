// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WebFindCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v13)
    ],
    products: [
        .library(name: "WebFindCore", targets: ["WebFindCore"])
    ],
    targets: [
        .target(
            name: "CSQLite",
            path: "Sources/CSQLite",
            publicHeadersPath: "include"
        ),
        .target(
            name: "WebFindCore",
            dependencies: ["CSQLite"],
            path: "Sources/WebFindCore"
        ),
        .testTarget(
            name: "WebFindCoreTests",
            dependencies: ["WebFindCore"],
            path: "Tests/WebFindCoreTests"
        )
    ]
)
