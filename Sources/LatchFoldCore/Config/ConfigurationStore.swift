import CryptoKit
import Foundation

/// Ablage des Konfigurationsschlüssels. Produktiv `HardwareConfigurationKeyStore`.
public protocol ConfigurationKeyStore: Sendable {
    func loadKey() throws -> Data?
    func storeKey(_ key: Data) throws
}

/// Ablage eines Blobs als Ganzes. Produktiv `FileBlobStore`.
public protocol ConfigurationBlobStore: Sendable {
    func loadBlob() throws -> Data?
    func storeBlob(_ blob: Data) throws
}

/// Lädt und speichert die Konfiguration. Auf der Disk liegt nur Chiffretext.
public struct ConfigurationStore<Keys: ConfigurationKeyStore, Blobs: ConfigurationBlobStore>: Sendable {
    static var keyLength: Int { SymmetricKeySize.bits256.bitCount / 8 }

    private let keys: Keys
    private let blobs: Blobs

    public init(keys: Keys, blobs: Blobs) {
        self.keys = keys
        self.blobs = blobs
    }

    /// Liefert die gespeicherte Konfiguration, oder die Vorgaben beim ersten Start.
    public func load() throws -> AppConfiguration {
        guard let blob = try blobs.loadBlob() else {
            return AppConfiguration()
        }
        guard let stored = try keys.loadKey() else {
            throw ConfigurationError.keyMissing
        }
        return try ConfigurationCipher.open(blob, key: SymmetricKey(data: stored))
    }

    /// Speichert die Konfiguration. Erzeugt beim ersten Mal den Schlüssel.
    public func save(
        _ configuration: AppConfiguration,
        using generator: inout some RandomNumberGenerator
    ) throws {
        let stored: Data
        if let existing = try keys.loadKey() {
            stored = existing
        } else {
            stored = RandomBytes.make(count: Self.keyLength, using: &generator)
            try keys.storeKey(stored)
        }
        try blobs.storeBlob(ConfigurationCipher.seal(configuration, key: SymmetricKey(data: stored)))
    }
}
