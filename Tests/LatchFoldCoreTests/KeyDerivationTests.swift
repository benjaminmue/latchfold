import CommonCrypto
import CryptoKit
import Foundation
import Testing
@testable import LatchFoldCore

private func data(of key: SymmetricKey) -> Data {
    key.withUnsafeBytes { Data($0) }
}

private func argon(memory: Int = 262_144, iterations: Int = 3, parallelism: Int = 1) -> KDFParameters {
    KDFParameters(algorithm: .argon2id, memoryKiB: memory, iterations: iterations, parallelism: parallelism)
}

private func pbkdf2(memory: Int = 0, iterations: Int = 600_000, parallelism: Int = 1) -> KDFParameters {
    KDFParameters(algorithm: .pbkdf2HmacSHA256, memoryKiB: memory, iterations: iterations, parallelism: parallelism)
}

@Suite struct KDFParametersTests {
    @Test func algorithmIdentifiersAreStable() {
        #expect(KDFAlgorithm.argon2id.rawValue == "argon2id")
        #expect(KDFAlgorithm.pbkdf2HmacSHA256.rawValue == "pbkdf2-hmac-sha256")
        #expect(KDFAlgorithm.allCases.count == 2)
    }

    @Test func limitsPerAlgorithm() {
        #expect(KDFAlgorithm.argon2id.limits
            == KDFLimits(memoryKiB: 19_456...4_194_304, iterations: 2...64, parallelism: 1...16))
        #expect(KDFAlgorithm.pbkdf2HmacSHA256.limits
            == KDFLimits(memoryKiB: 0...0, iterations: 600_000...10_000_000, parallelism: 1...1))
    }

    @Test func constants() {
        #expect(KDFParameters.minimumSaltLength == 16)
        #expect(KDFParameters.generatedSaltLength == 32)
        #expect(KDFParameters.derivedKeyLength == 32)
    }

    @Test func defaultsAreValid() throws {
        try KDFParameters.argon2idDefault.validate()
        try KDFParameters.pbkdf2Default.validate()
        #expect(KDFParameters.argon2idDefault == argon())
        #expect(KDFParameters.pbkdf2Default == pbkdf2())
    }

    @Test(arguments: [19_456, 262_144, 4_194_304])
    func argonMemoryInsideRange(memory: Int) throws {
        try argon(memory: memory).validate()
    }

    @Test(arguments: [-1, 0, 19_455, 4_194_305])
    func argonMemoryOutsideRange(memory: Int) {
        #expect(throws: KDFError.memoryOutOfRange(allowed: 19_456...4_194_304)) {
            try argon(memory: memory).validate()
        }
    }

    @Test(arguments: [2, 3, 64])
    func argonIterationsInsideRange(iterations: Int) throws {
        try argon(iterations: iterations).validate()
    }

    @Test(arguments: [-1, 0, 1, 65])
    func argonIterationsOutsideRange(iterations: Int) {
        #expect(throws: KDFError.iterationsOutOfRange(allowed: 2...64)) {
            try argon(iterations: iterations).validate()
        }
    }

    @Test(arguments: [1, 4, 16])
    func argonParallelismInsideRange(parallelism: Int) throws {
        try argon(parallelism: parallelism).validate()
    }

    @Test(arguments: [-1, 0, 17])
    func argonParallelismOutsideRange(parallelism: Int) {
        #expect(throws: KDFError.parallelismOutOfRange(allowed: 1...16)) {
            try argon(parallelism: parallelism).validate()
        }
    }

    @Test(arguments: [600_000, 10_000_000])
    func pbkdf2IterationsInsideRange(iterations: Int) throws {
        try pbkdf2(iterations: iterations).validate()
    }

    @Test(arguments: [0, 599_999, 10_000_001])
    func pbkdf2IterationsOutsideRange(iterations: Int) {
        #expect(throws: KDFError.iterationsOutOfRange(allowed: 600_000...10_000_000)) {
            try pbkdf2(iterations: iterations).validate()
        }
    }

    @Test func pbkdf2RejectsMemoryAndParallelism() {
        #expect(throws: KDFError.memoryOutOfRange(allowed: 0...0)) { try pbkdf2(memory: 1).validate() }
        #expect(throws: KDFError.parallelismOutOfRange(allowed: 1...1)) { try pbkdf2(parallelism: 2).validate() }
    }

    @Test func codableRoundTrip() throws {
        let encoded = try JSONEncoder().encode(argon())
        #expect(try JSONDecoder().decode(KDFParameters.self, from: encoded) == argon())
        #expect(String(decoding: encoded, as: UTF8.self).contains("\"argon2id\""))
    }
}

@Suite struct DeriveKeyTests {
    let kdf = FakeKeyDerivation()
    let salt = Data(repeating: 9, count: 16)

    @Test func returns256BitKey() throws {
        let key = try kdf.deriveKey(password: "pw", salt: salt, parameters: argon())
        #expect(key.bitCount == 256)
    }

    @Test func isDeterministic() throws {
        let first = try kdf.deriveKey(password: "pw", salt: salt, parameters: argon())
        let second = try kdf.deriveKey(password: "pw", salt: salt, parameters: argon())
        #expect(data(of: first) == data(of: second))
    }

    @Test func dependsOnPasswordSaltAndParameters() throws {
        let base = data(of: try kdf.deriveKey(password: "pw", salt: salt, parameters: argon()))
        let otherPassword = try kdf.deriveKey(password: "pW", salt: salt, parameters: argon())
        let otherSalt = try kdf.deriveKey(password: "pw", salt: Data(repeating: 8, count: 16), parameters: argon())
        let otherParameters = try kdf.deriveKey(password: "pw", salt: salt, parameters: argon(iterations: 4))
        #expect(base != data(of: otherPassword))
        #expect(base != data(of: otherSalt))
        #expect(base != data(of: otherParameters))
    }

    /// `ä` als ein Zeichen und als `a` mit kombinierendem Trema müssen denselben Schlüssel ergeben.
    @Test func normalizesPasswordToNFC() throws {
        let composed = try kdf.deriveKey(password: "pr\u{00E4}zise", salt: salt, parameters: argon())
        let decomposed = try kdf.deriveKey(password: "pra\u{0308}zise", salt: salt, parameters: argon())
        #expect(data(of: composed) == data(of: decomposed))
    }

    @Test func rejectsAlgorithmMismatch() {
        #expect(throws: KDFError.algorithmMismatch(expected: .pbkdf2HmacSHA256, actual: .argon2id)) {
            try kdf.deriveKey(password: "pw", salt: salt, parameters: pbkdf2())
        }
    }

    @Test func rejectsInvalidParameters() {
        #expect(throws: KDFError.iterationsOutOfRange(allowed: 2...64)) {
            try kdf.deriveKey(password: "pw", salt: salt, parameters: argon(iterations: 1))
        }
    }

    @Test func saltBoundary() throws {
        #expect(throws: KDFError.saltTooShort(minimum: 16)) {
            try kdf.deriveKey(password: "pw", salt: Data(repeating: 9, count: 15), parameters: argon())
        }
        #expect(throws: KDFError.saltTooShort(minimum: 16)) {
            try kdf.deriveKey(password: "pw", salt: Data(), parameters: argon())
        }
        _ = try kdf.deriveKey(password: "pw", salt: Data(repeating: 9, count: 16), parameters: argon())
        _ = try kdf.deriveKey(password: "pw", salt: Data(repeating: 9, count: 64), parameters: argon())
    }

    @Test(arguments: [0, 16, 31, 33])
    func rejectsWrongOutputLength(length: Int) {
        #expect(throws: KDFError.invalidOutputLength(length)) {
            try BrokenKeyDerivation(outputLength: length).deriveKey(password: "pw", salt: salt, parameters: argon())
        }
    }

    @Test func acceptsExactOutputLength() throws {
        _ = try BrokenKeyDerivation(outputLength: 32).deriveKey(password: "pw", salt: salt, parameters: argon())
    }

    @Test func passesImplementationErrorsThrough() {
        #expect(throws: BrokenKeyDerivation.Failure.boom) {
            try BrokenKeyDerivation(outputLength: nil).deriveKey(password: "pw", salt: salt, parameters: argon())
        }
    }
}

@Suite struct PBKDF2KeyDerivationTests {
    let kdf = PBKDF2KeyDerivation()

    private func raw(_ iterations: Int, password: String = "password", salt: String = "salt") throws -> String {
        try kdf.rawKey(
            secret: Data(password.utf8), salt: Data(salt.utf8), parameters: pbkdf2(iterations: iterations)
        ).hexString
    }

    @Test func declaresItsAlgorithm() {
        #expect(kdf.algorithm == .pbkdf2HmacSHA256)
    }

    /// Bekannte Testvektoren für PBKDF2-HMAC-SHA256 mit 32 Byte Ausgabe.
    @Test func matchesKnownVectors() throws {
        #expect(try raw(1) == "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b")
        #expect(try raw(2) == "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43")
        #expect(try raw(4096) == "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a")
    }

    @Test func emptyPasswordStillDerives() throws {
        #expect(try raw(1, password: "").count == 64)
    }

    @Test(arguments: [-1, Int(UInt32.max) + 1, Int.max])
    func rejectsIterationsOutsideUInt32(iterations: Int) {
        #expect(throws: KDFError.derivationFailed(status: Int32(kCCParamError))) {
            try raw(iterations)
        }
    }

    @Test func reportsCommonCryptoFailure() {
        #expect(throws: KDFError.derivationFailed(status: Int32(kCCParamError))) {
            try raw(0)
        }
    }

    /// Der ganze Weg mit den Vorgabewerten, also 600 000 Durchläufen.
    @Test func derivesThroughCheckedEntryPoint() throws {
        let salt = Data(repeating: 3, count: 16)
        let first = try kdf.deriveKey(password: Fixture.password, salt: salt, parameters: .pbkdf2Default)
        let second = try kdf.deriveKey(password: Fixture.password, salt: salt, parameters: .pbkdf2Default)
        #expect(first.bitCount == 256)
        #expect(data(of: first) == data(of: second))
    }

    @Test func refusesArgonParameters() {
        #expect(throws: KDFError.algorithmMismatch(expected: .argon2id, actual: .pbkdf2HmacSHA256)) {
            try kdf.deriveKey(password: "pw", salt: Data(repeating: 3, count: 16), parameters: .argon2idDefault)
        }
    }
}
