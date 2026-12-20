import CryptoKit
import Foundation

/// Alles, was LatchFold ausserhalb der Ordnerpakete speichert.
public struct AppConfiguration: Codable, Equatable, Sendable {
    public var settings = AppSettings()
    public var registry = FolderRegistry()
    /// Fehlt, solange kein App-Passwort gesetzt ist.
    public var appPassword: AppPasswordVerifier?
    /// Zähler der Fehlversuche am App-Passwort. Dieselben Stufen wie bei Ordnern, ohne Vernichten.
    public var appPasswordLockout = LockoutState()

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case settings, registry, appPassword, appPasswordLockout
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        settings = try container.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        registry = try container.decodeIfPresent(FolderRegistry.self, forKey: .registry) ?? FolderRegistry()
        appPassword = try container.decodeIfPresent(AppPasswordVerifier.self, forKey: .appPassword)
        appPasswordLockout = try container.decodeIfPresent(LockoutState.self, forKey: .appPasswordLockout)
            ?? LockoutState()
    }
}

public enum ConfigurationError: Error, Equatable, Sendable {
    /// Eine Konfiguration liegt vor, aber ihr Schlüssel fehlt.
    case keyMissing
    /// Der gespeicherte Schlüssel hat nicht 32 Byte.
    case invalidKey
    /// Falscher Schlüssel, veränderte Datei oder unlesbarer Inhalt.
    case unreadable
}

/// Verschlüsselt die Konfiguration als Ganzes mit AES-256-GCM.
public enum ConfigurationCipher {
    /// Bindet den Chiffretext an Zweck und Formatversion.
    private static let associatedData = Data("latchfold.config.v1".utf8)

    public static func seal(_ configuration: AppConfiguration, key: SymmetricKey) throws -> Data {
        try requireAES256(key)
        let plaintext = try JSONEncoder().encode(configuration)
        return try AuthenticatedCipher.seal(plaintext, key: key, authenticating: associatedData)
    }

    public static func open(_ blob: Data, key: SymmetricKey) throws -> AppConfiguration {
        try requireAES256(key)
        do {
            let plaintext = try AuthenticatedCipher.open(blob, key: key, authenticating: associatedData)
            return try JSONDecoder().decode(AppConfiguration.self, from: plaintext)
        } catch {
            throw ConfigurationError.unreadable
        }
    }

    private static func requireAES256(_ key: SymmetricKey) throws {
        guard key.bitCount == SymmetricKeySize.bits256.bitCount else {
            throw ConfigurationError.invalidKey
        }
    }
}
