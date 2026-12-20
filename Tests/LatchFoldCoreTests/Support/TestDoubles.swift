import CryptoKit
import Foundation
import Testing
@testable import LatchFoldCore

/// SplitMix64 mit festem Startwert. Macht Zufall in Tests wiederholbar.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64 = 1) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Schnelle Ableitung für Tests: SHA-256 über Geheimnis, Salt und Parameter.
/// Gibt sich als Argon2id aus, damit die produktiven Parameter ohne deren Kosten prüfbar sind.
struct FakeKeyDerivation: KeyDerivation {
    var algorithm = KDFAlgorithm.argon2id

    func rawKey(secret: Data, salt: Data, parameters: KDFParameters) throws -> Data {
        var hasher = SHA256()
        hasher.update(data: secret)
        hasher.update(data: salt)
        hasher.update(data: Data("\(parameters.memoryKiB)|\(parameters.iterations)|\(parameters.parallelism)".utf8))
        return Data(hasher.finalize())
    }
}

/// Liefert eine Ausgabe fester Länge oder wirft, um die Prüfungen in `deriveKey` zu treffen.
struct BrokenKeyDerivation: KeyDerivation {
    enum Failure: Error, Equatable { case boom }

    let algorithm = KDFAlgorithm.argon2id
    var outputLength: Int?

    func rawKey(secret: Data, salt: Data, parameters: KDFParameters) throws -> Data {
        guard let outputLength else { throw Failure.boom }
        return Data(repeating: 7, count: outputLength)
    }
}

extension P256.KeyAgreement.PrivateKey: KeyAgreementPrivateKey {}

/// Software-Schlüssel anstelle der Secure Enclave. Der Blob ist hier der Schlüssel selbst,
/// was nur für Tests taugt.
struct SoftwareKeyProvider: KeyAgreementKeyProvider {
    func createKey() throws -> Data {
        P256.KeyAgreement.PrivateKey().rawRepresentation
    }

    func loadKey(blob: Data) throws -> P256.KeyAgreement.PrivateKey {
        try P256.KeyAgreement.PrivateKey(rawRepresentation: blob)
    }
}

enum StoreFailure: Error, Equatable {
    case unavailable
}

/// Ablage im Arbeitsspeicher für Schlüssel und Konfiguration.
final class InMemoryStore: ConfigurationKeyStore, ConfigurationBlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    private var writes = 0
    private let failsOnWrite: Bool

    init(_ value: Data? = nil, failsOnWrite: Bool = false) {
        self.value = value
        self.failsOnWrite = failsOnWrite
    }

    var current: Data? { lock.withLock { value } }
    var writeCount: Int { lock.withLock { writes } }

    func loadKey() throws -> Data? { current }
    func loadBlob() throws -> Data? { current }
    func storeKey(_ key: Data) throws { try store(key) }
    func storeBlob(_ blob: Data) throws { try store(blob) }

    private func store(_ data: Data) throws {
        if failsOnWrite { throw StoreFailure.unavailable }
        lock.withLock {
            value = data
            writes += 1
        }
    }
}

enum Fixture {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let password = "correct horse battery"
    static let kdf = FakeKeyDerivation()
    static let parameters = KDFParameters.argon2idDefault

    static func vault(seed: UInt64 = 1, recoveryCodeCount: Int = RecoveryCode.defaultSetSize) throws -> NewVault {
        var generator = SeededGenerator(seed: seed)
        return try VaultHeader.create(
            password: password, parameters: parameters, kdf: kdf,
            recoveryCodeCount: recoveryCodeCount, using: &generator
        )
    }

    /// Header als veränderbares JSON-Objekt, um beschädigte Dateien nachzustellen.
    static func json(of header: VaultHeader) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: header.encoded())
        return try #require(object as? [String: Any])
    }

    static func data(from json: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: json)
    }
}
