import Foundation

/// Wo LatchFold seine eigenen Dateien ablegt. Alles liegt in einem Ordner.
public struct StorageLocations: Equatable, Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `~/Library/Application Support/LatchFold`. Legt nichts an.
    public static func standard() throws -> StorageLocations {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        return StorageLocations(directory: support.appendingPathComponent("LatchFold", isDirectory: true))
    }

    /// Verschlüsselte Konfiguration.
    public var configuration: URL {
        directory.appendingPathComponent("config.bin")
    }

    /// Konfigurationsschlüssel, gewickelt an den Hardware-Schlüssel.
    public var configurationKey: URL {
        directory.appendingPathComponent("config-key.json")
    }

    /// Schlüssel, der die Journale authentifiziert, gewickelt an den Hardware-Schlüssel. Liegt
    /// neben dem Ordner der Journale und nicht darin: dort zählt jede `.json` als Vorgang.
    public var journalKey: URL {
        directory.appendingPathComponent("journal-key.json")
    }

    /// Ordner für die Journale laufender Sperr- und Entschutz-Vorgänge.
    public var journal: URL {
        directory.appendingPathComponent("journal", isDirectory: true)
    }
}
