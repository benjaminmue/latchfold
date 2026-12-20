import Foundation
import LatchFoldCore

public enum PasswordProblem: Equatable, Sendable {
    case tooShort(minimum: Int)
    case mismatch
}

/// Eingabe eines neuen Passworts mit Wiederholung. Dieselbe Regel für Ordner- und App-Passwort.
public struct NewPasswordInput: Equatable, Sendable {
    public var password = ""
    public var confirmation = ""

    public init() {}

    /// Stufe für die Stärkeanzeige.
    public var strength: PasswordStrength {
        PasswordPolicy.strength(of: password)
    }

    /// Was die Oberfläche unter den Feldern meldet. Solange ein Feld noch leer ist, nichts:
    /// wer gerade erst tippt, soll keinen Fehler sehen.
    public var problem: PasswordProblem? {
        if password.isEmpty { return nil }
        if password.count < PasswordPolicy.minimumLength {
            return .tooShort(minimum: PasswordPolicy.minimumLength)
        }
        return confirmation.isEmpty || confirmation == password ? nil : .mismatch
    }

    public var isValid: Bool {
        (try? PasswordPolicy.validate(password, confirmation: confirmation)) != nil
    }
}
