import CryptoKit
import Foundation

/// Kennung des Verfahrens, wie sie im Header steht.
public enum KDFAlgorithm: String, Codable, Sendable, CaseIterable {
    case argon2id
    case pbkdf2HmacSHA256 = "pbkdf2-hmac-sha256"

    /// Erlaubte Bereiche je Verfahren.
    ///
    /// Die Untergrenzen folgen den OWASP-Empfehlungen. Die Obergrenzen verhindern, dass ein
    /// manipulierter Header die App mit absurden Werten lahmlegt.
    var limits: KDFLimits {
        switch self {
        case .argon2id:
            KDFLimits(memoryKiB: 19_456...4_194_304, iterations: 2...64, parallelism: 1...16)
        case .pbkdf2HmacSHA256:
            KDFLimits(memoryKiB: 0...0, iterations: 600_000...10_000_000, parallelism: 1...1)
        }
    }
}

struct KDFLimits: Equatable, Sendable {
    let memoryKiB: ClosedRange<Int>
    let iterations: ClosedRange<Int>
    let parallelism: ClosedRange<Int>
}

public enum KDFError: Error, Equatable, Sendable {
    case memoryOutOfRange(allowed: ClosedRange<Int>)
    case iterationsOutOfRange(allowed: ClosedRange<Int>)
    case parallelismOutOfRange(allowed: ClosedRange<Int>)
    /// libsodium nimmt für Argon2id nur genau 16 Byte. Dieselbe Länge gilt für alle Verfahren.
    case invalidSaltLength(required: Int)
    /// Der Header verlangt ein anderes Verfahren, als die Implementierung liefert.
    case algorithmMismatch(expected: KDFAlgorithm, actual: KDFAlgorithm)
    /// Die Implementierung hat nicht genau 32 Byte geliefert.
    case invalidOutputLength(Int)
    /// Die Implementierung selbst hat einen Fehler gemeldet.
    case derivationFailed(status: Int32)
}

/// Kostenparameter einer Schlüsselableitung. Der Salt gehört zum einzelnen Slot, nicht hierher.
public struct KDFParameters: Codable, Equatable, Sendable {
    /// Einzige erlaubte Salt-Länge: 128 Bit, wie RFC 9106 empfiehlt und libsodium verlangt.
    public static let saltLength = 16
    public static let derivedKeyLength = 32

    /// Vorgabe gemäss Plan: 256 MiB, 3 Durchläufe. Parallelität 1, weil libsodium nur das kennt.
    public static let argon2idDefault = KDFParameters(
        algorithm: .argon2id, memoryKiB: 262_144, iterations: 3, parallelism: 1
    )
    public static let pbkdf2Default = KDFParameters(
        algorithm: .pbkdf2HmacSHA256, memoryKiB: 0, iterations: 600_000, parallelism: 1
    )

    public let algorithm: KDFAlgorithm
    public let memoryKiB: Int
    public let iterations: Int
    public let parallelism: Int

    public init(algorithm: KDFAlgorithm, memoryKiB: Int, iterations: Int, parallelism: Int) {
        self.algorithm = algorithm
        self.memoryKiB = memoryKiB
        self.iterations = iterations
        self.parallelism = parallelism
    }

    /// Prüft die Werte gegen die Grenzen des Verfahrens.
    public func validate() throws {
        let limits = algorithm.limits
        guard limits.memoryKiB.contains(memoryKiB) else {
            throw KDFError.memoryOutOfRange(allowed: limits.memoryKiB)
        }
        guard limits.iterations.contains(iterations) else {
            throw KDFError.iterationsOutOfRange(allowed: limits.iterations)
        }
        guard limits.parallelism.contains(parallelism) else {
            throw KDFError.parallelismOutOfRange(allowed: limits.parallelism)
        }
    }
}

/// Schlüsselableitung aus einem Passwort.
///
/// Implementierungen liefern nur die rohe Ableitung. Alle Prüfungen liegen in `deriveKey`,
/// damit keine Implementierung sie vergessen kann.
public protocol KeyDerivation: Sendable {
    var algorithm: KDFAlgorithm { get }

    /// Rohe Ableitung ohne Prüfung der Eingaben. Nicht direkt aufrufen, sondern `deriveKey`.
    func rawKey(secret: Data, salt: Data, parameters: KDFParameters) throws -> Data
}

extension KeyDerivation {
    /// Leitet einen 256-Bit-Schlüssel ab und prüft vorher Verfahren, Parameter und Salt.
    ///
    /// Das Passwort wird nach NFC normalisiert. Sonst ergäbe ein `ä` als ein Zeichen einen
    /// anderen Schlüssel als ein `a` mit kombinierendem Trema, je nach Tastatur und Zwischenablage.
    public func deriveKey(password: String, salt: Data, parameters: KDFParameters) throws -> SymmetricKey {
        guard parameters.algorithm == algorithm else {
            throw KDFError.algorithmMismatch(expected: parameters.algorithm, actual: algorithm)
        }
        try parameters.validate()
        guard salt.count == KDFParameters.saltLength else {
            throw KDFError.invalidSaltLength(required: KDFParameters.saltLength)
        }
        let secret = Data(password.precomposedStringWithCanonicalMapping.utf8)
        let raw = try rawKey(secret: secret, salt: salt, parameters: parameters)
        guard raw.count == KDFParameters.derivedKeyLength else {
            throw KDFError.invalidOutputLength(raw.count)
        }
        return SymmetricKey(data: raw)
    }
}
