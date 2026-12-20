import Foundation

/// Zählerstand eines Ordners. Gespeichert im Register, siehe `RegisteredFolder.lockout`.
public struct LockoutState: Codable, Equatable, Sendable {
    /// Stufe, in der gerade gezählt wird. Steigt mit jeder Sperre.
    public var stageIndex: Int
    public var failuresInStage: Int
    /// Fehlversuche seit dem letzten Erfolg, über alle Stufen.
    public var totalFailures: Int
    public var lockedUntil: Date?

    public init(stageIndex: Int = 0, failuresInStage: Int = 0, totalFailures: Int = 0, lockedUntil: Date? = nil) {
        self.stageIndex = stageIndex
        self.failuresInStage = failuresInStage
        self.totalFailures = totalFailures
        self.lockedUntil = lockedUntil
    }
}

public enum LockoutEvent: Equatable, Sendable {
    case failedAttempt
    case successfulAttempt
    /// Kein Versuch, nur die Frage nach dem aktuellen Stand.
    case timeCheck
}

public enum LockoutDecision: Equatable, Sendable {
    /// Ein Versuch ist erlaubt. `remainingAttempts` zählt bis zur nächsten Sperre.
    case allowed(remainingAttempts: Int)
    case locked(until: Date)
    /// Die Schwelle zum Vernichten ist erreicht. Endgültig, auch ein Erfolg ändert nichts mehr.
    case destroy
}

public struct LockoutTransition: Equatable, Sendable {
    public let state: LockoutState
    public let decision: LockoutDecision
}

extension LockoutPolicy {
    /// Reine Zustandsmaschine: alter Stand, Ereignis und Zeit hinein, neuer Stand und Entscheid heraus.
    ///
    /// Regeln:
    /// - Während einer Sperre und nach `destroy` zählt kein Ereignis. Der Aufrufer fragt mit
    ///   `timeCheck`, bevor er ein Passwort überhaupt prüft.
    /// - Die Sperre endet genau zum Zeitpunkt `lockedUntil`.
    /// - Der letzte Fehlversuch einer Stufe löst die Sperre aus und schaltet eine Stufe weiter.
    ///   Nach der letzten Stufe wiederholt sich diese.
    /// - Ein Erfolg setzt alles zurück: Zähler der Stufe, Stufe und Gesamtzähler. Die Eskalation
    ///   und die Schwelle zum Vernichten beziehen sich damit auf Fehlversuche in Folge. Wer sein
    ///   Passwort kennt, sammelt über Monate keine Tippfehler bis zum Datenverlust an.
    /// - Die Zeit heilt nichts: ohne Erfolg bleiben Stufe und Gesamtzähler stehen.
    public func transition(from state: LockoutState, on event: LockoutEvent, at now: Date) -> LockoutTransition {
        if let threshold = destroyAfterTotalFailures, state.totalFailures >= threshold {
            return LockoutTransition(state: state, decision: .destroy)
        }
        if let until = state.lockedUntil, now < until {
            return LockoutTransition(state: state, decision: .locked(until: until))
        }

        var next = state
        next.lockedUntil = nil
        let stage = stage(at: state.stageIndex)

        switch event {
        case .timeCheck:
            break
        case .successfulAttempt:
            next = LockoutState()
        case .failedAttempt:
            next.failuresInStage += 1
            next.totalFailures += 1
            if let threshold = destroyAfterTotalFailures, next.totalFailures >= threshold {
                return LockoutTransition(state: next, decision: .destroy)
            }
            if next.failuresInStage >= stage.attempts {
                let until = now.advanced(by: stage.lockout)
                next.lockedUntil = until
                next.failuresInStage = 0
                next.stageIndex = min(max(state.stageIndex, 0) + 1, stages.count - 1)
                return LockoutTransition(state: next, decision: .locked(until: until))
            }
        }

        // Nach dem Kürzen einer Regel kann der gespeicherte Zähler über der Stufe liegen.
        // Ein Versuch bleibt dann, der nächste Fehler sperrt.
        let remaining = max(self.stage(at: next.stageIndex).attempts - next.failuresInStage, 1)
        return LockoutTransition(state: next, decision: .allowed(remainingAttempts: remaining))
    }

    /// Stufe zum Index. Ein Index ausserhalb der Liste, etwa nach dem Kürzen der Regel,
    /// landet auf der nächstliegenden Stufe.
    func stage(at index: Int) -> LockoutStage {
        stages[min(max(index, 0), stages.count - 1)]
    }
}
