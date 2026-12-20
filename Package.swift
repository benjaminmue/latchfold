// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LatchFold",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LatchFoldCore", targets: ["LatchFoldCore"]),
        .library(name: "LatchFoldCrypto", targets: ["LatchFoldCrypto"]),
        .library(name: "LatchFoldEngine", targets: ["LatchFoldEngine"]),
    ],
    dependencies: [
        // Einzige Abhängigkeit. Fest auf eine Version gesetzt, bringt libsodium statisch mit.
        .package(url: "https://github.com/jedisct1/swift-sodium", exact: "0.12.0"),
    ],
    targets: [
        // Reine Logik ohne UI, ohne Disk-Images und ohne Hardware.
        // Alles Systemnahe hängt über Protokolle an diesem Modul.
        .target(
            name: "LatchFoldCore",
            path: "Sources/LatchFoldCore"
        ),
        // Argon2id über libsodium und die Schlüssel der Secure Enclave.
        .target(
            name: "LatchFoldCrypto",
            dependencies: [
                "LatchFoldCore",
                .product(name: "Sodium", package: "swift-sodium"),
            ],
            path: "Sources/LatchFoldCrypto"
        ),
        // Verschlüsselte Disk-Images, Sperren und Entsperren mit Journal, offene Dateien.
        .target(
            name: "LatchFoldEngine",
            dependencies: ["LatchFoldCore"],
            path: "Sources/LatchFoldEngine"
        ),
        .testTarget(
            name: "LatchFoldCoreTests",
            dependencies: ["LatchFoldCore"],
            path: "Tests/LatchFoldCoreTests"
        ),
        .testTarget(
            name: "LatchFoldCryptoTests",
            dependencies: ["LatchFoldCrypto"],
            path: "Tests/LatchFoldCryptoTests"
        ),
        .testTarget(
            name: "LatchFoldEngineTests",
            dependencies: ["LatchFoldEngine"],
            path: "Tests/LatchFoldEngineTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
