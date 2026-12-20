import CryptoKit
import Foundation
import LatchFoldCore

/// SplitMix64 mit festem Startwert. Macht Zufall in Tests wiederholbar.
public struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    public init(seed: UInt64 = 1) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Schnelle Ableitung für Tests: SHA-256 über Geheimnis, Salt und Parameter.
/// Gibt sich als Argon2id aus, damit die produktiven Parameter ohne deren Kosten prüfbar sind.
public struct FakeKeyDerivation: KeyDerivation {
    public var algorithm = KDFAlgorithm.argon2id

    public init() {}

    public func rawKey(secret: Data, salt: Data, parameters: KDFParameters) throws -> Data {
        var hasher = SHA256()
        hasher.update(data: secret)
        hasher.update(data: salt)
        hasher.update(data: Data("\(parameters.memoryKiB)|\(parameters.iterations)|\(parameters.parallelism)".utf8))
        return Data(hasher.finalize())
    }
}

extension P256.KeyAgreement.PrivateKey: KeyAgreementPrivateKey {}

/// Software-Schlüssel anstelle der Secure Enclave. Der Blob ist hier der Schlüssel selbst,
/// was nur für Tests taugt.
public struct SoftwareKeyProvider: KeyAgreementKeyProvider {
    public init() {}

    public func createKey() throws -> Data {
        P256.KeyAgreement.PrivateKey().rawRepresentation
    }

    public func loadKey(blob: Data) throws -> P256.KeyAgreement.PrivateKey {
        try P256.KeyAgreement.PrivateKey(rawRepresentation: blob)
    }
}

public enum StoreFailure: Error, Equatable {
    case unavailable
}

/// Ablage im Arbeitsspeicher für Schlüssel und Konfiguration.
public final class InMemoryStore: ConfigurationKeyStore, ConfigurationBlobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?
    private var writes = 0
    private let failsOnWrite: Bool

    public init(_ value: Data? = nil, failsOnWrite: Bool = false) {
        self.value = value
        self.failsOnWrite = failsOnWrite
    }

    public var current: Data? { lock.withLock { value } }
    public var writeCount: Int { lock.withLock { writes } }

    public func loadKey() throws -> Data? { current }
    public func loadBlob() throws -> Data? { current }
    public func storeKey(_ key: Data) throws { try store(key) }
    public func storeBlob(_ blob: Data) throws { try store(blob) }

    private func store(_ data: Data) throws {
        if failsOnWrite { throw StoreFailure.unavailable }
        lock.withLock {
            value = data
            writes += 1
        }
    }
}
