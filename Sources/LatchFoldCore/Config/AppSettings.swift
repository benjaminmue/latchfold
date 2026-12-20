import Foundation

/// Einstellungen der App. Alle Felder haben Vorgaben, damit eine Konfiguration aus einer
/// älteren Version ohne die neueren Felder lesbar bleibt.
public struct AppSettings: Codable, Equatable, Sendable {
    public static let idleLockMinutesRange = 1...720

    /// Sperre nach Nichtbenutzung ein oder aus. Die Minuten bleiben beim Ausschalten erhalten.
    public var idleLockEnabled = true
    public var idleLockMinutes = 5
    public var lockoutPolicy = LockoutPolicy.standard
    /// Die Einstellungen verlangen das App-Passwort. Aus heisst: das Fenster öffnet sich direkt.
    public var requireAppPassword = true
    public var touchIDForSettings = false
    /// Sucht einmal pro Woche nach Updates. Den Abstand legt die App fest, nicht der Benutzer.
    public var checkForUpdatesAutomatically = true
    public var betaChannel = false

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case idleLockEnabled, idleLockMinutes, lockoutPolicy, requireAppPassword, touchIDForSettings
        // Der Name in der Datei stammt aus der Zeit vor den Updates und bleibt, damit eine
        // bestehende Konfiguration ihre Einstellung behält.
        case checkForUpdatesAutomatically = "checkForUpdatesDaily"
        case betaChannel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AppSettings()
        idleLockEnabled = try container.decodeIfPresent(Bool.self, forKey: .idleLockEnabled)
            ?? defaults.idleLockEnabled
        idleLockMinutes = try container.decodeIfPresent(Int.self, forKey: .idleLockMinutes)
            ?? defaults.idleLockMinutes
        lockoutPolicy = try container.decodeIfPresent(LockoutPolicy.self, forKey: .lockoutPolicy)
            ?? defaults.lockoutPolicy
        requireAppPassword = try container.decodeIfPresent(Bool.self, forKey: .requireAppPassword)
            ?? defaults.requireAppPassword
        touchIDForSettings = try container.decodeIfPresent(Bool.self, forKey: .touchIDForSettings)
            ?? defaults.touchIDForSettings
        checkForUpdatesAutomatically = try container.decodeIfPresent(
            Bool.self, forKey: .checkForUpdatesAutomatically
        ) ?? defaults.checkForUpdatesAutomatically
        betaChannel = try container.decodeIfPresent(Bool.self, forKey: .betaChannel)
            ?? defaults.betaChannel
    }

    /// Dieselben Einstellungen mit Minuten im erlaubten Bereich.
    public func sanitized() -> AppSettings {
        var clean = self
        clean.idleLockMinutes = min(
            max(idleLockMinutes, Self.idleLockMinutesRange.lowerBound),
            Self.idleLockMinutesRange.upperBound
        )
        return clean
    }

    /// Frist für `AutoLockMachine`. `nil`, wenn die Sperre nach Nichtbenutzung aus ist.
    public var idleTimeout: Duration? {
        idleLockEnabled ? .seconds(sanitized().idleLockMinutes * 60) : nil
    }
}
