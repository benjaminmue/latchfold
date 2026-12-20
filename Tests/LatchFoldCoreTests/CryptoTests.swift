import CryptoKit
import Foundation
import LatchFoldTestSupport
import Testing
@testable import LatchFoldCore

@Suite struct RandomBytesTests {
    @Test(arguments: [0, 1, 16, 32, 33])
    func producesRequestedCount(count: Int) {
        var generator = SeededGenerator()
        #expect(RandomBytes.make(count: count, using: &generator).count == count)
    }

    @Test func sameSeedGivesSameBytes() {
        var first = SeededGenerator(seed: 42)
        var second = SeededGenerator(seed: 42)
        #expect(RandomBytes.make(count: 32, using: &first) == RandomBytes.make(count: 32, using: &second))
    }

    @Test func differentSeedGivesDifferentBytes() {
        var first = SeededGenerator(seed: 1)
        var second = SeededGenerator(seed: 2)
        #expect(RandomBytes.make(count: 32, using: &first) != RandomBytes.make(count: 32, using: &second))
    }

    @Test func consecutiveCallsAdvanceTheGenerator() {
        var generator = SeededGenerator()
        let first = RandomBytes.make(count: 32, using: &generator)
        #expect(first != RandomBytes.make(count: 32, using: &generator))
    }

    @Test func systemGeneratorIsNotConstant() {
        var generator = SystemRandomNumberGenerator()
        let first = RandomBytes.make(count: 32, using: &generator)
        #expect(first != RandomBytes.make(count: 32, using: &generator))
    }
}

@Suite struct AuthenticatedCipherTests {
    let key = SymmetricKey(data: Data(repeating: 1, count: 32))
    let aad = Data("context".utf8)
    let plaintext = Data("secret payload".utf8)

    @Test func roundTrip() throws {
        let sealed = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: aad)
        #expect(try AuthenticatedCipher.open(sealed, key: key, authenticating: aad) == plaintext)
    }

    @Test func emptyPlaintextRoundTrip() throws {
        let sealed = try AuthenticatedCipher.seal(Data(), key: key, authenticating: aad)
        #expect(sealed.count == AuthenticatedCipher.overhead)
        #expect(try AuthenticatedCipher.open(sealed, key: key, authenticating: aad).isEmpty)
    }

    @Test func outputIsNonceCiphertextTag() throws {
        let sealed = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: aad)
        #expect(AuthenticatedCipher.overhead == 28)
        #expect(sealed.count == plaintext.count + 28)
        #expect(sealed.range(of: plaintext) == nil)
    }

    @Test func nonceIsFreshForEveryCall() throws {
        let first = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: aad)
        let second = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: aad)
        #expect(first != second)
    }

    @Test func wrongKeyFails() throws {
        let sealed = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: aad)
        let other = SymmetricKey(data: Data(repeating: 2, count: 32))
        #expect(throws: CipherError.authenticationFailed) {
            try AuthenticatedCipher.open(sealed, key: other, authenticating: aad)
        }
    }

    @Test func wrongAssociatedDataFails() throws {
        let sealed = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: aad)
        #expect(throws: CipherError.authenticationFailed) {
            try AuthenticatedCipher.open(sealed, key: key, authenticating: Data("other".utf8))
        }
    }

    /// Ein gekipptes Bit in Nonce, Chiffretext oder Tag muss auffallen.
    @Test(arguments: [0, 12, 41])
    func tamperedByteFails(index: Int) throws {
        var sealed = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: aad)
        sealed[index] ^= 0x01
        #expect(throws: CipherError.authenticationFailed) {
            try AuthenticatedCipher.open(sealed, key: key, authenticating: aad)
        }
    }

    @Test(arguments: [0, 1, 27])
    func tooShortInputFails(count: Int) {
        #expect(throws: CipherError.authenticationFailed) {
            try AuthenticatedCipher.open(Data(repeating: 0, count: count), key: key, authenticating: aad)
        }
    }

    @Test(arguments: [16, 24, 31, 33])
    func rejectsKeysThatAreNot256Bit(byteCount: Int) throws {
        let shortKey = SymmetricKey(data: Data(repeating: 1, count: byteCount))
        let sealed = try AuthenticatedCipher.seal(plaintext, key: key, authenticating: aad)
        #expect(throws: CipherError.invalidKeyLength) {
            try AuthenticatedCipher.seal(plaintext, key: shortKey, authenticating: aad)
        }
        #expect(throws: CipherError.invalidKeyLength) {
            try AuthenticatedCipher.open(sealed, key: shortKey, authenticating: aad)
        }
    }
}

@Suite struct SupportTests {
    @Test func hexStringIsLowercaseAndPadded() {
        #expect(Data([0x00, 0x0f, 0xa0, 0xff]).hexString == "000fa0ff")
        #expect(Data().hexString == "")
    }

    @Test func durationConvertsToSeconds() {
        #expect(Duration.seconds(90).timeInterval == 90)
        #expect(Duration.milliseconds(1500).timeInterval == 1.5)
        #expect(Duration.zero.timeInterval == 0)
    }

    @Test func dateAdvancesByDuration() {
        #expect(Fixture.now.advanced(by: .seconds(3600)) == Fixture.now.addingTimeInterval(3600))
        #expect(Fixture.now.advanced(by: .zero) == Fixture.now)
    }
}
