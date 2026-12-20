// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LatchFold",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LatchFoldCore", targets: ["LatchFoldCore"]),
    ],
    targets: [
        // Reine Logik ohne UI, ohne Disk-Images und ohne Schlüsselbund.
        // Alles Systemnahe hängt später über Protokolle an diesem Modul.
        .target(
            name: "LatchFoldCore",
            path: "Sources/LatchFoldCore"
        ),
        .testTarget(
            name: "LatchFoldCoreTests",
            dependencies: ["LatchFoldCore"],
            path: "Tests/LatchFoldCoreTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
