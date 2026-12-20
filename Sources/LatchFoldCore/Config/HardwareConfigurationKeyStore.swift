import Foundation

/// Ablage des Konfigurationsschlüssels, gewickelt an einen Hardware-Schlüssel.
///
/// Produktiv ein Secure-Enclave-Schlüssel ohne Biometrie. Ehrliche Grenze: so ein Schlüssel ist
/// an diesen Mac und die Anmeldung des Benutzers gebunden, nicht an LatchFold. Ein anderer
/// Prozess desselben Benutzers, der die Datei liest, kann ihn ebenfalls benutzen. Der Inhalt
/// der Ordner hängt davon nicht ab, nur Zähler, Register und der Prüfwert des App-Passworts.
public struct HardwareConfigurationKeyStore<Keys: KeyAgreementKeyProvider, Record: ConfigurationBlobStore>:
    ConfigurationKeyStore
{
    /// Bindet den gewickelten Schlüssel an Zweck und Formatversion.
    private static var associatedData: Data { Data("latchfold.config-key.v1".utf8) }

    private let keys: Keys
    private let record: Record

    public init(keys: Keys, record: Record) {
        self.keys = keys
        self.record = record
    }

    public func loadKey() throws -> Data? {
        guard let stored = try record.loadBlob() else { return nil }
        guard let wrapped = try? JSONDecoder().decode(HardwareWrappedKey.self, from: stored) else {
            throw ConfigurationError.unreadable
        }
        return try wrapped.unwrap(keys: keys, authenticating: Self.associatedData)
    }

    /// Erzeugt jedes Mal einen neuen Hardware-Schlüssel. Der alte Blob wird überschrieben.
    public func storeKey(_ key: Data) throws {
        let wrapped = try HardwareWrappedKey.wrap(key, keys: keys, authenticating: Self.associatedData)
        try record.storeBlob(JSONEncoder().encode(wrapped))
    }
}
