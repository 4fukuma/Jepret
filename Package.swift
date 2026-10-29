// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Jepret",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Jepret",
            path: "Sources/Jepret",
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Carbon"),
            ]
        )
    ]
)
