import Foundation
import LatchFoldTestSupport
import Testing
@testable import LatchFoldCore

@Suite struct RecoveryCodeTests {
    @Test func alphabetHasNoAmbiguousCharacters() {
        #expect(RecoveryCode.alphabet.count == 31)
        #expect(Set(RecoveryCode.alphabet).count == 31)
        for ambiguous in "0O1IL" {
            #expect(!RecoveryCode.alphabet.contains(ambiguous))
        }
        #expect(RecoveryCode.alphabet.allSatisfy { $0.isASCII && ($0.isNumber || $0.isUppercase) })
    }

    @Test func layoutConstants() {
        #expect(RecoveryCode.groupCount == 3)
        #expect(RecoveryCode.groupLength == 4)
        #expect(RecoveryCode.characterCount == 12)
        #expect(RecoveryCode.defaultSetSize == 8)
    }

    /// 12 Zeichen aus 31 ergeben rund 59.45 Bit, siehe Kommentar an `entropyBits`.
    @Test func entropyIsJustBelowSixtyBits() {
        #expect(abs(RecoveryCode.entropyBits - 59.45) < 0.01)
        #expect(RecoveryCode.entropyBits >= 59)
    }

    @Test func generatedCodeHasExpectedFormat() throws {
        var generator = SeededGenerator()
        for _ in 0 ..< 200 {
            let code = RecoveryCode.generate(using: &generator).formatted
            let groups = code.split(separator: "-", omittingEmptySubsequences: false)
            #expect(code.count == 14)
            #expect(groups.count == 3)
            #expect(groups.allSatisfy { $0.count == 4 && $0.allSatisfy(RecoveryCode.alphabet.contains) })
        }
    }

    @Test func generationIsDeterministicPerSeed() {
        var first = SeededGenerator(seed: 3)
        var second = SeededGenerator(seed: 3)
        var third = SeededGenerator(seed: 4)
        let code = RecoveryCode.generate(using: &first)
        #expect(code == RecoveryCode.generate(using: &second))
        #expect(code != RecoveryCode.generate(using: &third))
    }

    @Test func generationUsesTheWholeAlphabet() {
        var generator = SeededGenerator()
        var seen = Set<Character>()
        for _ in 0 ..< 200 {
            seen.formUnion(RecoveryCode.generate(using: &generator).formatted)
        }
        seen.remove("-")
        #expect(seen == Set(RecoveryCode.alphabet))
    }

    @Test func systemGeneratorProducesValidDistinctCodes() throws {
        var generator = SystemRandomNumberGenerator()
        let codes = RecoveryCode.generateSet(using: &generator)
        #expect(codes.count == 8)
        #expect(Set(codes).count == 8)
        for code in codes {
            #expect(try RecoveryCode(userInput: code.formatted) == code)
        }
    }

    @Test(arguments: [(-1, 0), (0, 0), (1, 1), (3, 3), (8, 8)])
    func setHasRequestedCount(requested: Int, expected: Int) {
        var generator = SeededGenerator()
        let codes = RecoveryCode.generateSet(count: requested, using: &generator)
        #expect(codes.count == expected)
        #expect(Set(codes).count == expected)
    }

    @Test(arguments: [
        "ABCD-EFGH-JKMN",
        "abcd-efgh-jkmn",
        "ABCDEFGHJKMN",
        "abcdefghjkmn",
        "  ABCD EFGH JKMN  ",
        "abcd efgh-jkmn\n",
        "ABCD\u{2013}EFGH\u{2012}JKMN",
        "A-B-C-D-E-F-G-H-J-K-M-N",
        "ABCD\tEFGH--JKMN",
    ])
    func userInputIsNormalized(input: String) throws {
        #expect(try RecoveryCode(userInput: input).formatted == "ABCD-EFGH-JKMN")
    }

    @Test(arguments: [("", 0), ("----", 0), ("ABCD-EFGH-JKM", 11), ("ABCD-EFGH-JKMNP", 13), ("ABCD", 4)])
    func wrongLengthIsRejected(input: String, length: Int) {
        #expect(throws: RecoveryCodeError.invalidLength(length)) { try RecoveryCode(userInput: input) }
    }

    @Test(arguments: ["0", "O", "1", "I", "L", "o", "i", "l", "!", "_", "\u{00C4}"])
    func foreignCharacterIsRejected(character: String) throws {
        let expected = try #require(character.uppercased().first)
        #expect(throws: RecoveryCodeError.invalidCharacter(expected)) {
            try RecoveryCode(userInput: "ABCD-EFGH-JKM" + character)
        }
    }

    @Test func equalCodesHashEqually() throws {
        let first = try RecoveryCode(userInput: "abcd efgh jkmn")
        let second = try RecoveryCode(userInput: "ABCD-EFGH-JKMN")
        #expect(first == second)
        #expect(Set([first, second]).count == 1)
    }
}
