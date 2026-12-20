import Foundation

public enum LockoutPolicyError: Error, Equatable, Sendable {
    case noStages
    /// Eine Stufe braucht mindestens einen Versuch.
    case invalidAttempts(stage: Int)
    /// Die Sperrdauer einer Stufe muss mindestens eine Sekunde betragen.
    case invalidLockout(stage: Int)
    /// Die Schwelle zum Vernichten muss mindestens 1 sein.
    case invalidDestroyThreshold
}

/// Eine Stufe der Regel: nach `attempts` Fehlversuchen folgt eine Sperre von `lockout`.
public struct LockoutStage: Codable, Equatable, Sendable {
    public let attempts: Int
    public let lockout: Duration

    public init(attempts: Int, lockout: Duration) {
        self.attempts = attempts
        self.lockout = lockout
    }

    private enum CodingKeys: String, CodingKey {
        case attempts
        case lockoutSeconds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        attempts = try container.decode(Int.self, forKey: .attempts)
        lockout = .seconds(try container.decode(Int64.self, forKey: .lockoutSeconds))
    }

    /// Speichert ganze Sekunden. Feinere Sperrdauern sind nicht vorgesehen.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(attempts, forKey: .attempts)
        try container.encode(lockout.components.seconds, forKey: .lockoutSeconds)
    }
}

/// Regel für Fehlversuche: Stufen in fester Reihenfolge, die letzte wiederholt sich.
public struct LockoutPolicy: Codable, Equatable, Sendable {
    public enum Preset: Sendable, CaseIterable {
        case standard, escalating, custom
    }

    /// 5 Versuche, dann 1 Stunde.
    public static let standard = LockoutPolicy(
        uncheckedStages: [LockoutStage(attempts: 5, lockout: .seconds(3600))],
        destroyAfterTotalFailures: nil
    )

    /// 5 Versuche, dann 1 Stunde. Weitere 5, dann 2 Stunden. Danach je 3, dann 24 Stunden.
    public static let escalating = LockoutPolicy(
        uncheckedStages: [
            LockoutStage(attempts: 5, lockout: .seconds(3600)),
            LockoutStage(attempts: 5, lockout: .seconds(7200)),
            LockoutStage(attempts: 3, lockout: .seconds(86400)),
        ],
        destroyAfterTotalFailures: nil
    )

    /// Ausgangspunkt für eine eigene Regel: je 3 Versuche, dann 15 Minuten, 1 Stunde, 1 Tag.
    /// Bewusst keine der beiden Vorgaben, damit "Eigene" nicht wie eine von ihnen aussieht.
    public static let customDefault = LockoutPolicy(
        uncheckedStages: [
            LockoutStage(attempts: 3, lockout: .seconds(900)),
            LockoutStage(attempts: 3, lockout: .seconds(3600)),
            LockoutStage(attempts: 3, lockout: .seconds(86400)),
        ],
        destroyAfterTotalFailures: nil
    )

    public let stages: [LockoutStage]
    /// Ordner vernichten nach so vielen Fehlversuchen seit dem letzten Erfolg. `nil` heisst aus.
    public let destroyAfterTotalFailures: Int?

    /// Eigene Regel. Wirft, wenn Stufen oder Schwelle unbrauchbar sind.
    public init(stages: [LockoutStage], destroyAfterTotalFailures: Int? = nil) throws {
        guard !stages.isEmpty else { throw LockoutPolicyError.noStages }
        for (index, stage) in stages.enumerated() {
            guard stage.attempts >= 1 else { throw LockoutPolicyError.invalidAttempts(stage: index) }
            guard stage.lockout >= .seconds(1) else { throw LockoutPolicyError.invalidLockout(stage: index) }
        }
        if let threshold = destroyAfterTotalFailures, threshold < 1 {
            throw LockoutPolicyError.invalidDestroyThreshold
        }
        self.init(uncheckedStages: stages, destroyAfterTotalFailures: destroyAfterTotalFailures)
    }

    private init(uncheckedStages: [LockoutStage], destroyAfterTotalFailures: Int?) {
        stages = uncheckedStages
        self.destroyAfterTotalFailures = destroyAfterTotalFailures
    }

    private enum CodingKeys: String, CodingKey {
        case stages
        case destroyAfterTotalFailures
    }

    /// Auch gespeicherte Regeln durchlaufen die Prüfung. Eine von Hand veränderte Konfiguration
    /// kann so keine Regel ohne Stufen einschleusen.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            stages: container.decode([LockoutStage].self, forKey: .stages),
            destroyAfterTotalFailures: container.decodeIfPresent(Int.self, forKey: .destroyAfterTotalFailures)
        )
    }

    /// Welche Vorgabe die Regel ist, für die Auswahl in den Einstellungen.
    /// Die Stufen entscheiden. Die Option zum Vernichten ist davon unabhängig.
    public var preset: Preset {
        switch stages {
        case Self.standard.stages: .standard
        case Self.escalating.stages: .escalating
        default: .custom
        }
    }

    /// Dieselben Stufen ohne Vernichten. Für das App-Passwort, an dem nichts zu vernichten ist.
    public var withoutDestroyThreshold: LockoutPolicy {
        LockoutPolicy(uncheckedStages: stages, destroyAfterTotalFailures: nil)
    }

    /// Dieselbe Regel mit anderer Schwelle zum Vernichten.
    public func withDestroyThreshold(_ threshold: Int?) throws -> LockoutPolicy {
        try LockoutPolicy(stages: stages, destroyAfterTotalFailures: threshold)
    }
}
