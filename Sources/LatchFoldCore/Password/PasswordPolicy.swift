import Foundation

public enum PasswordPolicyError: Error, Equatable, Sendable {
    case tooShort(minimum: Int)
    case mismatch
}

/// Stufe für die Stärkeanzeige in der Oberfläche.
public enum PasswordStrength: Int, Comparable, Sendable, CaseIterable {
    case weak, fair, good, strong

    public static func < (lhs: PasswordStrength, rhs: PasswordStrength) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Regeln für Ordner- und App-Passwörter.
public enum PasswordPolicy {
    public static let minimumLength = 12

    /// Prüft die Mindestlänge. Gezählt werden sichtbare Zeichen, nicht Bytes.
    public static func validate(_ password: String) throws {
        guard password.count >= minimumLength else {
            throw PasswordPolicyError.tooShort(minimum: minimumLength)
        }
    }

    /// Prüft Mindestlänge und Übereinstimmung mit der Wiederholung.
    public static func validate(_ password: String, confirmation: String) throws {
        try validate(password)
        guard password == confirmation else {
            throw PasswordPolicyError.mismatch
        }
    }

    /// Grobe Schätzung der Entropie in Bit.
    ///
    /// Heuristik: wirksame Länge mal log2 des Zeichenvorrats.
    /// - Zeichenvorrat: Summe der vorkommenden Klassen (Kleinbuchstaben 26, Grossbuchstaben 26,
    ///   Ziffern 10, übrige Zeichen 33).
    /// - Wirksame Länge: höchstens das Doppelte der Anzahl verschiedener Zeichen. Damit zählt
    ///   `aaaaaaaaaaaa` nicht wie zwölf unabhängige Zeichen.
    ///
    /// Wörterbücher und Tastaturmuster erkennt die Schätzung nicht. Sie ist eine Orientierung
    /// für die Anzeige, kein Sicherheitsnachweis.
    public static func estimatedEntropyBits(of password: String) -> Double {
        var pool = 0
        if password.contains(where: \.isLowercase) { pool += 26 }
        if password.contains(where: \.isUppercase) { pool += 26 }
        if password.contains(where: \.isNumber) { pool += 10 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { pool += 33 }
        guard pool > 0 else { return 0 }
        let effectiveLength = min(password.count, Set(password).count * 2)
        return Double(effectiveLength) * log2(Double(pool))
    }

    /// Stufe für die Anzeige. Unter der Mindestlänge immer `weak`.
    /// Schwellen: unter 50 Bit `weak`, unter 70 `fair`, unter 90 `good`, sonst `strong`.
    public static func strength(of password: String) -> PasswordStrength {
        guard password.count >= minimumLength else { return .weak }
        switch estimatedEntropyBits(of: password) {
        case ..<50: return .weak
        case ..<70: return .fair
        case ..<90: return .good
        default: return .strong
        }
    }
}
