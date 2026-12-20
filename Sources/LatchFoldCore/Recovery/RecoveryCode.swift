import Foundation

public enum RecoveryCodeError: Error, Equatable, Sendable {
    /// Nach dem Bereinigen bleiben nicht genau zwölf Zeichen.
    case invalidLength(Int)
    /// Zeichen ausserhalb des Alphabets, zum Beispiel `0`, `O`, `1`, `I` oder `L`.
    case invalidCharacter(Character)
}

/// Ein Wiederherstellungscode im Format `XXXX-XXXX-XXXX`.
public struct RecoveryCode: Equatable, Hashable, Sendable {
    /// 31 Zeichen ohne die verwechselbaren `0`, `O`, `1`, `I` und `L`.
    public static let alphabet: [Character] = Array("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
    public static let groupCount = 3
    public static let groupLength = 4
    public static let characterCount = groupCount * groupLength
    /// Anzahl Codes, die ein Ordner beim Sperren erhält.
    public static let defaultSetSize = 8

    /// Entropie eines Codes in Bit: 12 Zeichen aus 31, also rund 59.45.
    ///
    /// Die 60 Bit aus dem Plan wären nur mit 32 Zeichen erreichbar. Ohne die fünf
    /// verwechselbaren Zeichen bleiben aber 31, und das Format ist auf zwölf Stellen festgelegt.
    public static var entropyBits: Double {
        Double(characterCount) * log2(Double(alphabet.count))
    }

    /// Schreibweise mit Bindestrichen, so wie der Benutzer sie sieht.
    public let formatted: String

    /// Liest eine Benutzereingabe. Gross- und Kleinschreibung, Leerzeichen und Bindestriche
    /// spielen keine Rolle.
    public init(userInput: String) throws {
        let cleaned = userInput.uppercased().filter { !Self.isSeparator($0) }
        guard cleaned.count == Self.characterCount else {
            throw RecoveryCodeError.invalidLength(cleaned.count)
        }
        if let foreign = cleaned.first(where: { !Self.alphabet.contains($0) }) {
            throw RecoveryCodeError.invalidCharacter(foreign)
        }
        self.init(characters: Array(cleaned))
    }

    private init(characters: [Character]) {
        formatted = stride(from: 0, to: characters.count, by: Self.groupLength)
            .map { String(characters[$0 ..< $0 + Self.groupLength]) }
            .joined(separator: "-")
    }

    /// Zieht jedes Zeichen gleichverteilt aus dem Alphabet.
    public static func generate(using generator: inout some RandomNumberGenerator) -> RecoveryCode {
        var characters: [Character] = []
        for _ in 0 ..< characterCount {
            characters.append(alphabet[Int.random(in: alphabet.indices, using: &generator)])
        }
        return RecoveryCode(characters: characters)
    }

    public static func generateSet(
        count: Int = defaultSetSize,
        using generator: inout some RandomNumberGenerator
    ) -> [RecoveryCode] {
        var codes: [RecoveryCode] = []
        for _ in 0 ..< max(count, 0) {
            codes.append(generate(using: &generator))
        }
        return codes
    }

    /// Leerraum und jede Art von Strich gelten als Trennzeichen, auch die typografischen,
    /// die macOS beim Tippen oder Kopieren einsetzt.
    private static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace
            || character.unicodeScalars.allSatisfy { $0.properties.generalCategory == .dashPunctuation }
    }
}
