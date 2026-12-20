import Foundation
import LatchFoldCore

/// Laden und Speichern der Konfiguration, ohne die Typen der Ablage dahinter.
public protocol ConfigurationPersisting: Sendable {
    func load() throws -> AppConfiguration
    func save(_ configuration: AppConfiguration) throws
}

extension ConfigurationStore: ConfigurationPersisting {
    /// Speichert mit dem Zufallsgenerator des Systems.
    public func save(_ configuration: AppConfiguration) throws {
        var generator = SystemRandomNumberGenerator()
        try save(configuration, using: &generator)
    }
}
