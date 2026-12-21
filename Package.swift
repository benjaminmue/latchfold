// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LatchFold",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "LatchFoldCore", targets: ["LatchFoldCore"]),
        .library(name: "LatchFoldCrypto", targets: ["LatchFoldCrypto"]),
        .library(name: "LatchFoldEngine", targets: ["LatchFoldEngine"]),
        .library(name: "LatchFoldBridge", targets: ["LatchFoldBridge"]),
        .library(name: "LatchFoldAppKit", targets: ["LatchFoldAppKit"]),
        .executable(name: "LatchFold", targets: ["LatchFold"]),
        .executable(name: "LatchFoldFinder", targets: ["LatchFoldFinder"]),
    ],
    dependencies: [
        // Fest auf eine Version gesetzt, bringt libsodium statisch mit.
        .package(url: "https://github.com/jedisct1/swift-sodium", exact: "0.12.0"),
        // Updates der App. Nur das Programm der App hängt daran, keine der Bibliotheken.
        // Das Framework legt `scripts/build-app.sh` ins Bundle.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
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
        // Was App und Finder-Erweiterung austauschen: URL-Aufträge, Meldungen, Menülogik.
        // Ohne Abhängigkeiten, damit die Erweiterung in ihrer Sandbox klein bleibt.
        .target(
            name: "LatchFoldBridge",
            path: "Sources/LatchFoldBridge"
        ),
        // Die gesamte Logik der App ohne Fenster: Ordnerdienst, Prüfung eingehender Aufträge,
        // Zustände von Assistent, Entsperr-Panel, Einstellungen und erstem Start.
        .target(
            name: "LatchFoldAppKit",
            dependencies: ["LatchFoldCore", "LatchFoldCrypto", "LatchFoldEngine", "LatchFoldBridge"],
            path: "Sources/LatchFoldAppKit"
        ),
        // Die App: Einstieg, Fenster und Systemanbindung. Dünn, ohne eigene Logik.
        .executableTarget(
            name: "LatchFold",
            dependencies: [
                "LatchFoldAppKit", "LatchFoldBridge", "LatchFoldCore", "LatchFoldCrypto", "LatchFoldEngine",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/LatchFold",
            linkerSettings: [
                .linkedFramework("FinderSync"),
                // Sparkle.framework liegt im Bundle unter Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        // Die Finder-Erweiterung. Ihr `main` (ExtensionEntry.swift) übergibt sofort an
        // `NSExtensionMain` aus Foundation. Ein eigenes `main` statt `-e _NSExtensionMain`,
        // weil SwiftPM 6.3 beim Bauen der Tests jedes Programm auf `<Ziel>_main` umleitet.
        // `scripts/build-app.sh` legt das Programm ins `.appex`.
        .executableTarget(
            name: "LatchFoldFinder",
            dependencies: ["LatchFoldBridge"],
            path: "Sources/LatchFoldFinder",
            swiftSettings: [.unsafeFlags(["-parse-as-library", "-application-extension"])],
            linkerSettings: [
                .linkedFramework("FinderSync"),
                .unsafeFlags(["-Xlinker", "-application_extension"]),
            ]
        ),
        // Testhelfer, die mehrere Testmodule brauchen.
        .target(
            name: "LatchFoldTestSupport",
            dependencies: ["LatchFoldCore"],
            path: "Tests/LatchFoldTestSupport"
        ),
        .testTarget(
            name: "LatchFoldCoreTests",
            dependencies: ["LatchFoldCore", "LatchFoldTestSupport"],
            path: "Tests/LatchFoldCoreTests"
        ),
        .testTarget(
            name: "LatchFoldCryptoTests",
            dependencies: ["LatchFoldCrypto"],
            path: "Tests/LatchFoldCryptoTests"
        ),
        .testTarget(
            name: "LatchFoldEngineTests",
            dependencies: ["LatchFoldEngine", "LatchFoldTestSupport"],
            path: "Tests/LatchFoldEngineTests"
        ),
        .testTarget(
            name: "LatchFoldBridgeTests",
            dependencies: ["LatchFoldBridge"],
            path: "Tests/LatchFoldBridgeTests"
        ),
        .testTarget(
            name: "LatchFoldAppKitTests",
            dependencies: ["LatchFoldAppKit", "LatchFoldTestSupport"],
            path: "Tests/LatchFoldAppKitTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
