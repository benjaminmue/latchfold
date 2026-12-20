import CryptoKit
import Foundation

public enum CipherError: Error, Equatable, Sendable {
    /// Der Schlüssel hat nicht genau 256 Bit.
    case invalidKeyLength
    /// Falscher Schlüssel, falsche Zusatzdaten oder veränderter Chiffretext.
    /// AES-GCM kann diese Fälle nicht unterscheiden.
    case authenticationFailed
}

/// AES-256-GCM als einzige Stelle im Modul, die verschlüsselt.
///
/// Ausgabeformat: Nonce (12 Byte), Chiffretext, Tag (16 Byte).
enum AuthenticatedCipher {
    /// Länge von Nonce und Tag zusammen, also der Zuwachs gegenüber dem Klartext.
    static let overhead = 12 + 16

    static func seal(_ plaintext: Data, key: SymmetricKey, authenticating associatedData: Data) throws -> Data {
        try requireAES256(key)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: associatedData)
        return Data(box.nonce) + box.ciphertext + box.tag
    }

    static func open(_ sealed: Data, key: SymmetricKey, authenticating associatedData: Data) throws -> Data {
        try requireAES256(key)
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            return try AES.GCM.open(box, using: key, authenticating: associatedData)
        } catch {
            throw CipherError.authenticationFailed
        }
    }

    private static func requireAES256(_ key: SymmetricKey) throws {
        guard key.bitCount == 256 else { throw CipherError.invalidKeyLength }
    }
}
