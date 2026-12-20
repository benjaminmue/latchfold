import CommonCrypto
import Foundation

/// PBKDF2-HMAC-SHA256 über CommonCrypto.
///
/// Nur Referenz und Rückfallebene. Produktiv ist Argon2id vorgesehen, weil PBKDF2 keinen
/// Speicher bindet und sich auf Grafikkarten billig angreifen lässt.
public struct PBKDF2KeyDerivation: KeyDerivation {
    public let algorithm = KDFAlgorithm.pbkdf2HmacSHA256

    public init() {}

    public func rawKey(secret: Data, salt: Data, parameters: KDFParameters) throws -> Data {
        guard let rounds = UInt32(exactly: parameters.iterations) else {
            throw KDFError.derivationFailed(status: Int32(kCCParamError))
        }
        let password = secret.map { CChar(bitPattern: $0) }
        let saltBytes = [UInt8](salt)
        var derived = [UInt8](repeating: 0, count: KDFParameters.derivedKeyLength)
        let status = CCKeyDerivationPBKDF(
            CCPBKDFAlgorithm(kCCPBKDF2),
            password, password.count,
            saltBytes, saltBytes.count,
            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
            rounds,
            &derived, derived.count
        )
        guard status == kCCSuccess else {
            throw KDFError.derivationFailed(status: status)
        }
        return Data(derived)
    }
}
