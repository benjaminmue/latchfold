import Foundation
import LatchFoldTestSupport
import Testing
@testable import LatchFoldCore

@Suite struct PasswordPolicyTests {
    @Test func minimumLengthIsTwelve() {
        #expect(PasswordPolicy.minimumLength == 12)
    }

    @Test(arguments: ["", "a", "elevenchars"])
    func shorterThanTwelveIsRejected(password: String) {
        #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) { try PasswordPolicy.validate(password) }
    }

    @Test(arguments: ["twelve chars", "thirteen chars", "aaaaaaaaaaaa"])
    func twelveOrMoreIsAccepted(password: String) throws {
        try PasswordPolicy.validate(password)
    }

    /// Ein Umlaut zählt als ein Zeichen, obwohl er in UTF-8 zwei Bytes belegt.
    @Test func lengthCountsCharactersNotBytes() throws {
        #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) {
            try PasswordPolicy.validate("\u{00E4}\u{00F6}\u{00FC}\u{00E4}\u{00F6}\u{00FC}\u{00E4}\u{00F6}\u{00FC}\u{00E4}\u{00F6}")
        }
        try PasswordPolicy.validate("\u{00E4}\u{00F6}\u{00FC}\u{00E4}\u{00F6}\u{00FC}\u{00E4}\u{00F6}\u{00FC}\u{00E4}\u{00F6}\u{00FC}")
    }

    @Test func confirmationMustMatch() throws {
        try PasswordPolicy.validate("twelve chars", confirmation: "twelve chars")
        #expect(throws: PasswordPolicyError.mismatch) {
            try PasswordPolicy.validate("twelve chars", confirmation: "twelve charS")
        }
        #expect(throws: PasswordPolicyError.mismatch) {
            try PasswordPolicy.validate("twelve chars", confirmation: "")
        }
    }

    @Test func lengthIsCheckedBeforeConfirmation() {
        #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) {
            try PasswordPolicy.validate("short", confirmation: "other")
        }
        #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) {
            try PasswordPolicy.validate("short", confirmation: "short")
        }
    }

    @Test func entropyOfEmptyPasswordIsZero() {
        #expect(PasswordPolicy.estimatedEntropyBits(of: "") == 0)
    }

    /// Jede Zeichenklasse trägt ihren Vorrat bei: 26, 26, 10 und 33.
    @Test(arguments: [
        ("abcd", 26), ("ABCD", 26), ("1234", 10), ("!?#-", 33), ("    ", 33),
        ("abCD", 52), ("ab12", 36), ("aB1!", 95), ("a1!?", 69),
    ])
    func entropyUsesCharacterClassPool(password: String, pool: Int) {
        let distinct = Set(password).count
        let expected = Double(min(password.count, distinct * 2)) * log2(Double(pool))
        #expect(abs(PasswordPolicy.estimatedEntropyBits(of: password) - expected) < 0.0001)
    }

    @Test func repeatedCharactersCountAtMostTwice() {
        let single = PasswordPolicy.estimatedEntropyBits(of: "aaaaaaaaaaaa")
        #expect(abs(single - 2 * log2(26)) < 0.0001)
        let pair = PasswordPolicy.estimatedEntropyBits(of: "abababababab")
        #expect(abs(pair - 4 * log2(26)) < 0.0001)
        let full = PasswordPolicy.estimatedEntropyBits(of: "abcdefabcdef")
        #expect(abs(full - 12 * log2(26)) < 0.0001)
    }

    @Test(arguments: ["", "aB3!", "aB3!aB3!xY9", "Tr0ub4dor&3"])
    func belowMinimumLengthIsAlwaysWeak(password: String) {
        #expect(PasswordPolicy.strength(of: password) == .weak)
    }

    /// Schwellen bei 50, 70 und 90 Bit.
    @Test(arguments: [
        ("aaaaaaaaaaaa", PasswordStrength.weak),       // 9.4 Bit
        ("123456789012", .weak),                       // 39.9 Bit
        ("abcdefghijkl", .fair),                       // 56.4 Bit
        ("abcdefghijklmn", .fair),                     // 65.8 Bit
        ("abcdefGHIJKL", .fair),                       // 68.4 Bit
        ("abcdefghijklmno", .good),                    // 70.5 Bit
        ("abcdEFGH1234", .good),                       // 71.5 Bit
        ("abcdEFGH12!?", .good),                       // 78.8 Bit
        ("abcdEFGH12!?xy", .strong),                   // 92.0 Bit
        ("correct horse battery staple", .strong),
    ])
    func strengthFollowsThresholds(password: String, expected: PasswordStrength) {
        #expect(PasswordPolicy.strength(of: password) == expected)
    }

    @Test func strengthLevelsAreOrdered() {
        #expect(PasswordStrength.allCases == [.weak, .fair, .good, .strong])
        #expect(PasswordStrength.weak < .fair)
        #expect(PasswordStrength.fair < .good)
        #expect(PasswordStrength.good < .strong)
        #expect(!(PasswordStrength.strong < .strong))
    }
}

@Suite struct AppPasswordVerifierTests {
    private func make(_ password: String = Fixture.password, seed: UInt64 = 1) throws -> AppPasswordVerifier {
        var generator = SeededGenerator(seed: seed)
        return try AppPasswordVerifier.create(
            password: password, parameters: Fixture.parameters, kdf: Fixture.kdf, using: &generator
        )
    }

    @Test func correctPasswordVerifies() throws {
        #expect(try make().verify(Fixture.password, kdf: Fixture.kdf))
    }

    @Test(arguments: ["", "correct horse batter", "Correct horse battery", "correct horse battery "])
    func wrongPasswordDoesNotVerify(password: String) throws {
        #expect(try !make().verify(password, kdf: Fixture.kdf))
    }

    @Test func storesParametersSaltAndCodeOnly() throws {
        let verifier = try make()
        #expect(verifier.kdf == Fixture.parameters)
        #expect(verifier.salt.count == 16)
        #expect(verifier.verifier.count == 32)
        let text = String(decoding: try JSONEncoder().encode(verifier), as: UTF8.self)
        #expect(!text.contains(Fixture.password))
        #expect(!text.contains(Data(Fixture.password.utf8).base64EncodedString()))
    }

    /// Gespeichert ist nicht der abgeleitete Schlüssel selbst, sondern ein HMAC darunter.
    @Test func storedCodeIsNotTheDerivedKey() throws {
        let verifier = try make()
        let key = try Fixture.kdf.deriveKey(
            password: Fixture.password, salt: verifier.salt, parameters: verifier.kdf
        )
        #expect(key.withUnsafeBytes { Data($0) } != verifier.verifier)
    }

    @Test func samePasswordGivesDifferentVerifiers() throws {
        let first = try make(seed: 1)
        let second = try make(seed: 2)
        #expect(first.salt != second.salt)
        #expect(first.verifier != second.verifier)
    }

    @Test func passwordLengthBoundary() throws {
        #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) { try make("elevenchars") }
        #expect(try make("twelve chars").verify("twelve chars", kdf: Fixture.kdf))
    }

    @Test func invalidParametersAreRejected() {
        var generator = SeededGenerator()
        let weak = KDFParameters(algorithm: .argon2id, memoryKiB: 1, iterations: 3, parallelism: 1)
        #expect(throws: KDFError.memoryOutOfRange(allowed: 19_456...4_194_304)) {
            try AppPasswordVerifier.create(
                password: Fixture.password, parameters: weak, kdf: Fixture.kdf, using: &generator
            )
        }
    }

    @Test func tamperedVerifierNeverMatches() throws {
        let original = try make()
        var code = original.verifier
        code[0] ^= 0x01
        let tampered = AppPasswordVerifier(kdf: original.kdf, salt: original.salt, verifier: code)
        #expect(try !tampered.verify(Fixture.password, kdf: Fixture.kdf))

        let truncated = AppPasswordVerifier(kdf: original.kdf, salt: original.salt, verifier: Data())
        #expect(try !truncated.verify(Fixture.password, kdf: Fixture.kdf))
    }

    @Test func verifySurfacesKDFErrors() throws {
        let verifier = try make()
        #expect(throws: KDFError.algorithmMismatch(expected: .argon2id, actual: .pbkdf2HmacSHA256)) {
            try verifier.verify(Fixture.password, kdf: PBKDF2KeyDerivation())
        }
    }

    @Test func codableRoundTrip() throws {
        let verifier = try make()
        let decoded = try JSONDecoder().decode(AppPasswordVerifier.self, from: JSONEncoder().encode(verifier))
        #expect(decoded == verifier)
        #expect(try decoded.verify(Fixture.password, kdf: Fixture.kdf))
    }
}
