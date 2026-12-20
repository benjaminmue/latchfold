import CryptoKit
import Foundation

/// Prüfwert für das App-Passwort. Das Passwort selbst wird nie gespeichert.
///
/// Gespeichert ist ein HMAC unter dem abgeleiteten Schlüssel. Wer die Konfiguration liest,
/// muss für jeden Rateversuch die volle Schlüsselableitung bezahlen.
public struct AppPasswordVerifier: Codable, Equatable, Sendable {
    /// Fester Text, über den der HMAC gebildet wird.
    private static let label = Data("latchfold.app-password.v1".utf8)

    public let kdf: KDFParameters
    public let salt: Data
    public let verifier: Data

    public static func create(
        password: String,
        parameters: KDFParameters,
        kdf: some KeyDerivation,
        using generator: inout some RandomNumberGenerator
    ) throws -> AppPasswordVerifier {
        try PasswordPolicy.validate(password)
        let salt = RandomBytes.make(count: KDFParameters.generatedSaltLength, using: &generator)
        let key = try kdf.deriveKey(password: password, salt: salt, parameters: parameters)
        let code = HMAC<SHA256>.authenticationCode(for: label, using: key)
        return AppPasswordVerifier(kdf: parameters, salt: salt, verifier: Data(code))
    }

    /// Leitet erneut ab und vergleicht in konstanter Zeit.
    public func verify(_ password: String, kdf: some KeyDerivation) throws -> Bool {
        let key = try kdf.deriveKey(password: password, salt: salt, parameters: self.kdf)
        return HMAC<SHA256>.isValidAuthenticationCode(verifier, authenticating: Self.label, using: key)
    }
}
