import Foundation

/// Ablage eines Schlüssels von LatchFold, gewickelt an einen Hardware-Schlüssel: der Schlüssel
/// der Konfiguration und der Schlüssel, der die Journale authentifiziert.
///
/// Produktiv ein Secure-Enclave-Schlüssel ohne Biometrie. Ehrliche Grenze: so ein Schlüssel ist
/// an diesen Mac und die Anmeldung des Benutzers gebunden, nicht an LatchFold. Ein anderer
/// Prozess desselben Benutzers, der die Datei liest, kann ihn ebenfalls benutzen. Der Inhalt
/// der Ordner hängt davon nicht ab, nur Zähler, Register und der Prüfwert des App-Passworts.
public struct HardwareConfigurationKeyStore<Keys: KeyAgreementKeyProvider, Record: ConfigurationBlobStore>:
    ConfigurationKeyStore
{
    /// Wofür der gewickelte Schlüssel gilt. Der Zweck ist an den Blob gebunden: ein Blob für
    /// den einen Zweck lässt sich nicht als Schlüssel für den anderen unterschieben.
    public enum Purpose: String, Sendable, CaseIterable {
        case configuration = "latchfold.config-key.v1"
        case journal = "latchfold.journal-key.v1"
    }

    private let keys: Keys
    private let record: Record
    private let purpose: Purpose

    public init(keys: Keys, record: Record, purpose: Purpose = .configuration) {
        self.keys = keys
        self.record = record
        self.purpose = purpose
    }

    /// Bindet den gewickelten Schlüssel an Zweck und Formatversion.
    private var associatedData: Data { Data(purpose.rawValue.utf8) }

    public func loadKey() throws -> Data? {
        guard let stored = try record.loadBlob() else { return nil }
        guard let wrapped = try? JSONDecoder().decode(HardwareWrappedKey.self, from: stored) else {
            throw ConfigurationError.unreadable
        }
        return try wrapped.unwrap(keys: keys, authenticating: associatedData)
    }

    /// Erzeugt jedes Mal einen neuen Hardware-Schlüssel. Der alte Blob wird überschrieben.
    public func storeKey(_ key: Data) throws {
        let wrapped = try HardwareWrappedKey.wrap(key, keys: keys, authenticating: associatedData)
        try record.storeBlob(JSONEncoder().encode(wrapped))
    }
}
