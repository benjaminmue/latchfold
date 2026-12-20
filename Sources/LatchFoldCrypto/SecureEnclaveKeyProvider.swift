import CryptoKit
import Foundation
import LatchFoldCore
import Security

extension SecureEnclave.P256.KeyAgreement.PrivateKey: KeyAgreementPrivateKey {}

public enum SecureEnclaveError: Error, Equatable, Sendable {
    /// Das System hat die Zugriffsregel für den Schlüssel nicht angelegt.
    case accessControlUnavailable
}

/// Schlüssel der Secure Enclave, deren Blob LatchFold selbst speichert.
///
/// Der Schlüsselbund scheidet aus: ohne Team-ID verweigert er Einträge mit Fehler -34018.
/// Der Blob ist kein Schlüsselmaterial im Klartext, sondern nur von der Secure Enclave dieses
/// Macs lesbar.
public struct SecureEnclaveKeyProvider: KeyAgreementKeyProvider {
    public enum Protection: Sendable, CaseIterable {
        /// Ohne Benutzerabfrage nutzbar, solange der Mac entsperrt ist. Für die Konfiguration.
        case deviceOnly
        /// Jede Nutzung verlangt Touch ID. Der Schlüssel wird ungültig, sobald Fingerabdrücke
        /// hinzukommen oder entfernt werden.
        case currentBiometry

        var flags: SecAccessControlCreateFlags {
            switch self {
            case .deviceOnly: [.privateKeyUsage]
            case .currentBiometry: [.privateKeyUsage, .biometryCurrentSet]
            }
        }
    }

    /// Fehlt auf Macs ohne Apple-Chip und ohne T2.
    public static var isAvailable: Bool {
        SecureEnclave.isAvailable
    }

    public let protection: Protection

    public init(protection: Protection) {
        self.protection = protection
    }

    /// Das Erzeugen verlangt auch bei `currentBiometry` keinen Fingerabdruck, erst die Nutzung.
    public func createKey() throws -> Data {
        guard let accessControl = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, protection.flags, nil
        ) else {
            throw SecureEnclaveError.accessControlUnavailable
        }
        return try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: accessControl).dataRepresentation
    }

    /// Das Laden verlangt ebenfalls keinen Fingerabdruck.
    public func loadKey(blob: Data) throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
        try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob)
    }
}
