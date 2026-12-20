import Foundation
import LatchFoldCore

public enum AppAuthenticationResult: Equatable, Sendable {
    case granted
    case wrongPassword(remainingAttempts: Int)
    case blocked(until: Date)
}

extension FolderService {
    /// Solange kein App-Passwort gesetzt ist, zeigt die App nur die Einrichtung.
    public var needsFirstRun: Bool {
        configuration.appPassword == nil
    }

    public func settings() -> AppSettings {
        configuration.settings
    }

    /// Ändert die Einstellungen, speichert sie und wertet laufende Fristen neu aus.
    @discardableResult
    public func updateSettings(_ change: @Sendable (inout AppSettings) -> Void) throws -> AppSettings {
        try commit { configuration in
            change(&configuration.settings)
            configuration.settings = configuration.settings.sanitized()
        }
        rescheduleAutoLock()
        return configuration.settings
    }

    /// Setzt das App-Passwort bei der Einrichtung. Später führt nur `changeAppPassword` zu einem neuen.
    public func setInitialAppPassword(_ password: String, confirmation: String) throws {
        guard needsFirstRun else {
            throw FolderServiceError.appPasswordAlreadySet
        }
        try storeAppPassword(password, confirmation: confirmation)
    }

    /// Prüft das App-Passwort. Fehlversuche zählen nach denselben Stufen wie bei Ordnern,
    /// vernichtet wird hier nie etwas.
    public func verifyAppPassword(_ password: String) throws -> AppAuthenticationResult {
        guard let verifier = configuration.appPassword else {
            throw FolderServiceError.appPasswordNotSet
        }
        let policy = configuration.settings.lockoutPolicy.withoutDestroyThreshold
        let now = environment.now()
        if case .locked(let until) = policy.transition(
            from: configuration.appPasswordLockout, on: .timeCheck, at: now
        ).decision {
            return .blocked(until: until)
        }
        let isCorrect = try verifier.verify(password, kdf: environment.kdf)
        let transition = policy.transition(
            from: configuration.appPasswordLockout, on: isCorrect ? .successfulAttempt : .failedAttempt, at: now
        )
        if transition.state != configuration.appPasswordLockout {
            try commit { $0.appPasswordLockout = transition.state }
        }
        switch transition.decision {
        case .allowed(let remainingAttempts):
            return isCorrect ? .granted : .wrongPassword(remainingAttempts: remainingAttempts)
        case .locked(let until):
            return .blocked(until: until)
        case .destroy:
            // Kommt nicht vor: die Regel oben hat keine Schwelle zum Vernichten.
            return .blocked(until: .distantFuture)
        }
    }

    /// Ersetzt das App-Passwort, wenn das bisherige stimmt.
    public func changeAppPassword(
        current: String, new: String, confirmation: String
    ) throws -> AppAuthenticationResult {
        try PasswordPolicy.validate(new, confirmation: confirmation)
        let result = try verifyAppPassword(current)
        if result == .granted {
            try storeAppPassword(new, confirmation: confirmation)
        }
        return result
    }

    private func storeAppPassword(_ password: String, confirmation: String) throws {
        try PasswordPolicy.validate(password, confirmation: confirmation)
        var generator = SystemRandomNumberGenerator()
        let verifier = try AppPasswordVerifier.create(
            password: password, parameters: environment.kdfParameters, kdf: environment.kdf, using: &generator
        )
        try commit { $0.appPassword = verifier }
    }
}
