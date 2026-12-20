import Foundation

/// Ein Schlüsselslot: der Ordnerschlüssel, gewickelt mit einem aus einem Geheimnis
/// abgeleiteten Schlüssel. Jeder Slot hat einen eigenen Salt.
public struct KeySlot: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case password
        case recovery
    }

    /// Länge des gewickelten Schlüssels: Nonce, 32 Byte Schlüssel, Tag.
    static let wrappedKeyLength = FolderKey.byteCount + AuthenticatedCipher.overhead

    public let id: String
    public let kind: Kind
    public let salt: Data
    public let wrappedKey: Data

    /// Wickelt `folderKey` mit dem aus `secret` abgeleiteten Schlüssel.
    static func seal(
        _ folderKey: FolderKey,
        id: String,
        kind: Kind,
        secret: String,
        formatVersion: Int,
        parameters: KDFParameters,
        kdf: some KeyDerivation,
        using generator: inout some RandomNumberGenerator
    ) throws -> KeySlot {
        let salt = RandomBytes.make(count: KDFParameters.generatedSaltLength, using: &generator)
        let wrappingKey = try kdf.deriveKey(password: secret, salt: salt, parameters: parameters)
        let wrapped = try AuthenticatedCipher.seal(
            folderKey.bytes,
            key: wrappingKey,
            authenticating: associatedData(formatVersion: formatVersion, slotID: id)
        )
        return KeySlot(id: id, kind: kind, salt: salt, wrappedKey: wrapped)
    }

    /// Packt den Ordnerschlüssel aus. Wirft `CipherError.authenticationFailed` bei falschem Geheimnis.
    func open(
        secret: String,
        formatVersion: Int,
        parameters: KDFParameters,
        kdf: some KeyDerivation
    ) throws -> FolderKey {
        let wrappingKey = try kdf.deriveKey(password: secret, salt: salt, parameters: parameters)
        let bytes = try AuthenticatedCipher.open(
            wrappedKey,
            key: wrappingKey,
            authenticating: Self.associatedData(formatVersion: formatVersion, slotID: id)
        )
        return try FolderKey(bytes: bytes)
    }

    /// Zusatzdaten binden den Chiffretext an Formatversion und Slot. Ein Slot lässt sich damit
    /// weder unter anderer Kennung noch in einem Header anderer Version wiederverwenden.
    static func associatedData(formatVersion: Int, slotID: String) -> Data {
        Data("latchfold.vault.v\(formatVersion)|\(slotID)".utf8)
    }
}
