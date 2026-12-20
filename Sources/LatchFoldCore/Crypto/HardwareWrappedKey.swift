import CryptoKit
import Foundation

/// Privater P-256-Schlüssel für die Schlüsselvereinbarung.
///
/// Produktiv ein Schlüssel der Secure Enclave, der den Mac nie verlässt. Die Rechnung dahinter
/// ist dieselbe wie bei einem Software-Schlüssel, deshalb lässt sie sich ohne Hardware testen.
public protocol KeyAgreementPrivateKey {
    var publicKey: P256.KeyAgreement.PublicKey { get }
    func sharedSecretFromKeyAgreement(with publicKeyShare: P256.KeyAgreement.PublicKey) throws -> SharedSecret
}

/// Erzeugt und lädt solche Schlüssel. Der Blob ist die einzige Form, in der ein Schlüssel
/// gespeichert wird. Bei der Secure Enclave ist er nur auf diesem Mac brauchbar.
public protocol KeyAgreementKeyProvider: Sendable {
    associatedtype Key: KeyAgreementPrivateKey

    /// Erzeugt einen neuen Schlüssel und gibt seinen Blob zurück.
    func createKey() throws -> Data
    func loadKey(blob: Data) throws -> Key
}

/// Ein Geheimnis, gewickelt an einen Hardware-Schlüssel (ECIES-Art).
///
/// Ablauf: flüchtiger P-256-Schlüssel, ECDH mit dem öffentlichen Schlüssel des Empfängers,
/// HKDF-SHA256, AES-256-GCM. Zum Auspacken braucht es den privaten Schlüssel des Empfängers,
/// bei Touch ID also den Fingerabdruck.
public struct HardwareWrappedKey: Codable, Equatable, Sendable {
    /// Länge eines öffentlichen P-256-Schlüssels im X9.63-Format.
    static let publicKeyLength = 65
    private static let derivationLabel = Data("latchfold.key-agreement.v1".utf8)

    /// Blob des Empfängerschlüssels, wie ihn `KeyAgreementKeyProvider.createKey` geliefert hat.
    public let keyBlob: Data
    /// Öffentlicher Teil des flüchtigen Schlüssels, X9.63.
    let ephemeralPublicKey: Data
    /// Nonce, Chiffretext und Tag.
    let sealedSecret: Data

    /// Erzeugt einen neuen Empfängerschlüssel und wickelt `secret` an ihn.
    public static func wrap(
        _ secret: Data,
        keys: some KeyAgreementKeyProvider,
        authenticating associatedData: Data
    ) throws -> HardwareWrappedKey {
        let blob = try keys.createKey()
        let recipient = try keys.loadKey(blob: blob).publicKey
        return try seal(secret, keyBlob: blob, recipient: recipient, authenticating: associatedData)
    }

    /// Lädt den Empfängerschlüssel aus dem Blob und packt das Geheimnis aus.
    public func unwrap(keys: some KeyAgreementKeyProvider, authenticating associatedData: Data) throws -> Data {
        try open(with: keys.loadKey(blob: keyBlob), authenticating: associatedData)
    }

    /// Der flüchtige Schlüssel kommt aus dem Zufallsgenerator des Systems und wird nach dem
    /// Wickeln verworfen.
    static func seal(
        _ secret: Data,
        keyBlob: Data,
        recipient: P256.KeyAgreement.PublicKey,
        authenticating associatedData: Data
    ) throws -> HardwareWrappedKey {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublicKey = ephemeral.publicKey.x963Representation
        let wrappingKey = wrappingKey(
            from: try ephemeral.sharedSecretFromKeyAgreement(with: recipient),
            ephemeralPublicKey: ephemeralPublicKey,
            recipient: recipient
        )
        return HardwareWrappedKey(
            keyBlob: keyBlob,
            ephemeralPublicKey: ephemeralPublicKey,
            sealedSecret: try AuthenticatedCipher.seal(secret, key: wrappingKey, authenticating: associatedData)
        )
    }

    /// Wirft `CipherError.authenticationFailed` bei falschem Schlüssel oder verändertem Inhalt.
    /// Fehler der Schlüsselvereinbarung selbst, etwa ein abgebrochener Touch-ID-Dialog,
    /// gehen unverändert an den Aufrufer.
    func open(with privateKey: some KeyAgreementPrivateKey, authenticating associatedData: Data) throws -> Data {
        guard let ephemeral = try? P256.KeyAgreement.PublicKey(x963Representation: ephemeralPublicKey) else {
            throw CipherError.authenticationFailed
        }
        let wrappingKey = Self.wrappingKey(
            from: try privateKey.sharedSecretFromKeyAgreement(with: ephemeral),
            ephemeralPublicKey: ephemeralPublicKey,
            recipient: privateKey.publicKey
        )
        return try AuthenticatedCipher.open(sealedSecret, key: wrappingKey, authenticating: associatedData)
    }

    /// Beide öffentlichen Schlüssel gehen als Salt in die Ableitung ein. Der Chiffretext ist
    /// damit an genau dieses Schlüsselpaar gebunden.
    private static func wrappingKey(
        from sharedSecret: SharedSecret,
        ephemeralPublicKey: Data,
        recipient: P256.KeyAgreement.PublicKey
    ) -> SymmetricKey {
        sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: ephemeralPublicKey + recipient.x963Representation,
            sharedInfo: derivationLabel,
            outputByteCount: SymmetricKeySize.bits256.bitCount / 8
        )
    }
}
