import CryptoKit
import Foundation
import LatchFoldCore
import LatchFoldCrypto
import Testing

private func data(hex: String) -> Data {
    var bytes: [UInt8] = []
    var rest = Substring(hex)
    while let byte = UInt8(rest.prefix(2), radix: 16) {
        bytes.append(byte)
        rest = rest.dropFirst(2)
    }
    return Data(bytes)
}

private func data(of key: SymmetricKey) -> Data {
    key.withUnsafeBytes { Data($0) }
}

/// Kleinste erlaubte Kosten, damit Tests ohne festen Erwartungswert schnell bleiben.
private let cheap = KDFParameters(algorithm: .argon2id, memoryKiB: 19_456, iterations: 2, parallelism: 1)

/// Erwartungswerte aus einer zweiten, unabhängigen Implementierung (OpenSSL 3.6.2):
/// `openssl kdf -keylen 32 -kdfopt pass:<Passwort> -kdfopt hexsalt:<Salt> -kdfopt iter:<t>
///  -kdfopt memcost:<KiB> -kdfopt lanes:1 ARGON2ID`
///
/// Der Vektor aus RFC 9106 lässt sich mit libsodium nicht rechnen: er verlangt vier Spuren,
/// ein Geheimnis und Zusatzdaten, die `crypto_pwhash` nicht kennt.
struct KnownAnswer: Sendable, CustomTestStringConvertible {
    let password: String
    let saltHex: String
    let memoryKiB: Int
    let iterations: Int
    let keyHex: String

    var testDescription: String { "m=\(memoryKiB) t=\(iterations)" }

    static let all = [
        KnownAnswer(
            password: "password", saltHex: "000102030405060708090a0b0c0d0e0f", memoryKiB: 65_536, iterations: 3,
            keyHex: "def6fd068289b9a0cf1114f8e978a2c4dab6faef377d895b9c2d59fc93fc5653"
        ),
        // Die Vorgabe von LatchFold: 256 MiB, 3 Durchläufe.
        KnownAnswer(
            password: "correct horse battery staple", saltHex: "a0a1a2a3a4a5a6a7a8a9aaabacadaeaf",
            memoryKiB: 262_144, iterations: 3,
            keyHex: "77417aec4083361ac0e25c771adb5c7e50c965650b54cb4bd25c99368e0171c0"
        ),
        // Passwort mit Umlaut, als UTF-8 in NFC: 5a c3 bc 72 69 63 68.
        KnownAnswer(
            password: "Z\u{00FC}rich", saltHex: "ffffffffffffffffffffffffffffffff", memoryKiB: 19_456, iterations: 2,
            keyHex: "205bdf61ef13244582409c8faa0658ae7ae94e654d2817624a627b1b30bfa459"
        ),
    ]

    var parameters: KDFParameters {
        KDFParameters(algorithm: .argon2id, memoryKiB: memoryKiB, iterations: iterations, parallelism: 1)
    }
}

@Suite struct Argon2idKeyDerivationTests {
    let kdf = Argon2idKeyDerivation()
    let salt = Data(repeating: 9, count: 16)

    @Test func identifiesAsArgon2id() {
        #expect(kdf.algorithm == .argon2id)
    }

    @Test func defaultParametersAreThePlannedOnes() {
        #expect(KDFParameters.argon2idDefault == KnownAnswer.all[1].parameters)
    }

    @Test(arguments: KnownAnswer.all)
    func rawKeyMatchesKnownAnswer(vector: KnownAnswer) throws {
        let raw = try kdf.rawKey(
            secret: Data(vector.password.utf8), salt: data(hex: vector.saltHex), parameters: vector.parameters
        )
        #expect(raw == data(hex: vector.keyHex))
    }

    @Test(arguments: KnownAnswer.all)
    func checkedEntryPointMatchesKnownAnswer(vector: KnownAnswer) throws {
        let key = try kdf.deriveKey(
            password: vector.password, salt: data(hex: vector.saltHex), parameters: vector.parameters
        )
        #expect(data(of: key) == data(hex: vector.keyHex))
    }

    /// `ü` als `u` mit kombinierendem Trema ergibt denselben Schlüssel wie der Vektor in NFC.
    @Test func decomposedPasswordMatchesKnownAnswer() throws {
        let vector = KnownAnswer.all[2]
        let key = try kdf.deriveKey(
            password: "Zu\u{0308}rich", salt: data(hex: vector.saltHex), parameters: vector.parameters
        )
        #expect(data(of: key) == data(hex: vector.keyHex))
    }

    @Test func dependsOnEveryInput() throws {
        let base = try kdf.rawKey(secret: Data("pw".utf8), salt: salt, parameters: cheap)
        #expect(base.count == 32)
        #expect(try kdf.rawKey(secret: Data("pw".utf8), salt: salt, parameters: cheap) == base)
        #expect(try kdf.rawKey(secret: Data("pW".utf8), salt: salt, parameters: cheap) != base)
        #expect(try kdf.rawKey(secret: Data("pw".utf8), salt: Data(repeating: 8, count: 16), parameters: cheap) != base)
        let moreIterations = KDFParameters(algorithm: .argon2id, memoryKiB: 19_456, iterations: 3, parallelism: 1)
        #expect(try kdf.rawKey(secret: Data("pw".utf8), salt: salt, parameters: moreIterations) != base)
        let moreMemory = KDFParameters(algorithm: .argon2id, memoryKiB: 19_457, iterations: 2, parallelism: 1)
        #expect(try kdf.rawKey(secret: Data("pw".utf8), salt: salt, parameters: moreMemory) != base)
    }

    @Test func acceptsEmptySecret() throws {
        #expect(try kdf.rawKey(secret: Data(), salt: salt, parameters: cheap).count == 32)
    }

    /// libsodium rechnet nur mit einer Spur. Andere Werte sind im Header erlaubt, hier nicht.
    @Test(arguments: [0, 2, 4, 16])
    func rejectsOtherParallelism(parallelism: Int) {
        let parameters = KDFParameters(algorithm: .argon2id, memoryKiB: 19_456, iterations: 2, parallelism: parallelism)
        #expect(throws: KDFError.parallelismOutOfRange(allowed: 1...1)) {
            try kdf.rawKey(secret: Data("pw".utf8), salt: salt, parameters: parameters)
        }
    }

    @Test func checkedEntryPointRejectsOtherParallelism() {
        let parameters = KDFParameters(algorithm: .argon2id, memoryKiB: 19_456, iterations: 2, parallelism: 4)
        #expect(throws: KDFError.parallelismOutOfRange(allowed: 1...1)) {
            try kdf.deriveKey(password: "pw", salt: salt, parameters: parameters)
        }
    }

    /// Ohne die Prüfungen von `deriveKey` lehnt libsodium selbst ab.
    @Test(arguments: [0, 15, 17, 32])
    func rawKeyReportsSaltOfOtherLength(length: Int) {
        #expect(throws: KDFError.derivationFailed(status: -1)) {
            try kdf.rawKey(secret: Data("pw".utf8), salt: Data(repeating: 9, count: length), parameters: cheap)
        }
    }

    @Test func rawKeyReportsCostsBelowLibsodiumLimits() {
        let tooLittleMemory = KDFParameters(algorithm: .argon2id, memoryKiB: 1, iterations: 2, parallelism: 1)
        #expect(throws: KDFError.derivationFailed(status: -1)) {
            try kdf.rawKey(secret: Data("pw".utf8), salt: salt, parameters: tooLittleMemory)
        }
        let noIterations = KDFParameters(algorithm: .argon2id, memoryKiB: 19_456, iterations: 0, parallelism: 1)
        #expect(throws: KDFError.derivationFailed(status: -1)) {
            try kdf.rawKey(secret: Data("pw".utf8), salt: salt, parameters: noIterations)
        }
    }

    @Test func checkedEntryPointRejectsInvalidInput() {
        #expect(throws: KDFError.invalidSaltLength(required: 16)) {
            try kdf.deriveKey(password: "pw", salt: Data(repeating: 9, count: 32), parameters: cheap)
        }
        #expect(throws: KDFError.algorithmMismatch(expected: .pbkdf2HmacSHA256, actual: .argon2id)) {
            try kdf.deriveKey(password: "pw", salt: salt, parameters: .pbkdf2Default)
        }
        let weak = KDFParameters(algorithm: .argon2id, memoryKiB: 19_455, iterations: 2, parallelism: 1)
        #expect(throws: KDFError.memoryOutOfRange(allowed: 19_456...4_194_304)) {
            try kdf.deriveKey(password: "pw", salt: salt, parameters: weak)
        }
    }

    /// Ein ganzer Header mit echter Ableitung: Passwort, Wiederherstellungscode, falsches Passwort.
    @Test func protectsAVaultHeader() throws {
        var generator = SystemRandomNumberGenerator()
        let vault = try VaultHeader.create(
            password: "correct horse battery", parameters: cheap, kdf: kdf, recoveryCodeCount: 1, using: &generator
        )
        var header = try VaultHeader.decode(vault.header.encoded())
        #expect(try header.unlock(password: "correct horse battery", kdf: kdf) == vault.folderKey)
        #expect(throws: VaultHeaderError.wrongPassword) { try header.unlock(password: "wrong horse battery", kdf: kdf) }
        #expect(try header.unlock(recoveryCode: vault.recoveryCodes[0].formatted, kdf: kdf) == vault.folderKey)
        #expect(header.remainingRecoveryCodes == 0)
    }

    @Test func verifiesAnAppPassword() throws {
        var generator = SystemRandomNumberGenerator()
        let verifier = try AppPasswordVerifier.create(
            password: "correct horse battery", parameters: cheap, kdf: kdf, using: &generator
        )
        #expect(try verifier.verify("correct horse battery", kdf: kdf))
        #expect(try !verifier.verify("wrong horse battery", kdf: kdf))
    }
}
