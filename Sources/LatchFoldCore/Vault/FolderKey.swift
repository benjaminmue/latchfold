import CryptoKit
import Foundation

public enum FolderKeyError: Error, Equatable, Sendable {
    case invalidLength(Int)
}

/// Der 256-Bit-Schlüssel eines Ordners. Lebt nur im Arbeitsspeicher.
public struct FolderKey: Equatable, Sendable {
    public static let byteCount = 32

    /// Fester Text für den Prüfwert. Trennt diese Verwendung des Schlüssels von jeder anderen.
    private static let checkValueLabel = Data("latchfold.folder-key.check.v1".utf8)

    let bytes: Data

    init(bytes: Data) throws {
        guard bytes.count == Self.byteCount else {
            throw FolderKeyError.invalidLength(bytes.count)
        }
        self.bytes = bytes
    }

    public static func random(using generator: inout some RandomNumberGenerator) -> FolderKey {
        FolderKey(unchecked: RandomBytes.make(count: byteCount, using: &generator))
    }

    private init(unchecked bytes: Data) {
        self.bytes = bytes
    }

    /// Passphrase für das verschlüsselte Image: der Schlüssel als 64 Hex-Zeichen.
    public var hexPassphrase: String {
        bytes.hexString
    }

    /// Prüfwert, der im Header steht. Er verrät nichts über den Schlüssel, lässt aber erkennen,
    /// ob ein übergebener Schlüssel wirklich zu diesem Ordner gehört.
    var checkValue: Data {
        Data(HMAC<SHA256>.authenticationCode(for: Self.checkValueLabel, using: SymmetricKey(data: bytes)))
    }

    /// Vergleicht in konstanter Zeit.
    func matches(checkValue: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(
            checkValue, authenticating: Self.checkValueLabel, using: SymmetricKey(data: bytes)
        )
    }
}
