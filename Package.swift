// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "kokokamo",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "KokokamoCore", path: "src/KokokamoCore"),
        .executableTarget(
            name: "KokokamoApp",
            dependencies: ["KokokamoCore"],
            path: "src/KokokamoApp"
        ),
        .testTarget(
            name: "KokokamoCoreTests",
            dependencies: ["KokokamoCore"],
            path: "tests/KokokamoCoreTests"
        ),
    ]
)
