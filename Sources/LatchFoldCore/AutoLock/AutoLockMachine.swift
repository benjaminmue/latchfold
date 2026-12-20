import Foundation

public enum LockReason: String, Equatable, Sendable, CaseIterable {
    case idleTimeout
    case systemSleep
    case screenLock
    case sessionEnd
    case manual

    /// Nur die Sperre wegen Nichtbenutzung lässt sich durch erneute Benutzung abbrechen.
    var isCancellable: Bool {
        self == .idleTimeout
    }
}

public enum AutoLockEvent: Equatable, Sendable {
    /// Der Ordner wurde entsperrt. Finder zeigt ihn danach an.
    case unlocked
    /// Finder zeigt den Ordner in mindestens einem Fenster, oder in keinem mehr.
    case finderVisibilityChanged(isVisible: Bool)
    /// Ergebnis der Prüfung, ob eine App eine Datei im Ordner offen hält.
    case openFilesChecked(hasOpenFiles: Bool)
    /// Ein mit `scheduleCheck` bestellter Zeitpunkt ist erreicht.
    case timerTick
    case systemWillSleep
    case screenLocked
    /// Abmelden, Neustart oder Ausschalten.
    case sessionEnding
    case manualLock
    case lockSucceeded
    /// Das Sperren ist gescheitert, weil noch Dateien offen sind.
    case lockFailed
}

public enum AutoLockAction: Equatable, Sendable {
    /// Jetzt sperren. Der Aufrufer meldet das Ergebnis mit `lockSucceeded` oder `lockFailed`.
    case lockNow(reason: LockReason)
    /// Zu diesem Zeitpunkt offene Dateien prüfen, das Ergebnis mit `openFilesChecked` melden
    /// und danach `timerTick` senden. Ein neuer Auftrag ersetzt den vorherigen.
    case scheduleCheck(at: Date)
}

/// Zustand eines Ordners aus Sicht der automatischen Sperre.
public struct AutoLockState: Equatable, Sendable {
    public var isUnlocked = false
    public var isVisibleInFinder = false
    public var hasOpenFiles = false
    /// Seit wann der Ordner unbenutzt ist: nicht sichtbar und keine offenen Dateien.
    public var idleSince: Date?
    /// Sperre, die verlangt, aber noch nicht gelungen ist.
    public var pendingLock: LockReason?

    public init() {}

    var isInUse: Bool {
        isVisibleInFinder || hasOpenFiles
    }
}

public struct AutoLockTransition: Equatable, Sendable {
    public let state: AutoLockState
    public let actions: [AutoLockAction]
}

/// Reine Zustandsmaschine für die automatische Sperre eines Ordners.
///
/// Regeln:
/// - Ruhezustand, Bildschirmsperre, Sitzungsende und manuelles Sperren sperren sofort.
///   Das ist nicht abschaltbar.
/// - Die Frist für Nichtbenutzung läuft nur, wenn Finder den Ordner nicht zeigt und keine Datei
///   offen ist. Wird der Ordner wieder sichtbar oder ist eine Datei offen, verfällt die Frist
///   und beginnt später von vorn.
/// - Scheitert das Sperren an offenen Dateien, wird nichts erzwungen. Die Maschine versucht es
///   nach `retryInterval` erneut.
public struct AutoLockMachine: Equatable, Sendable {
    public static let defaultRetryInterval: Duration = .seconds(30)

    /// Frist für Nichtbenutzung. `nil` schaltet diese Sperre ab.
    public let idleTimeout: Duration?
    /// Abstand zwischen Wiederholungen und zwischen Prüfungen, solange Dateien offen sind.
    public let retryInterval: Duration

    public init(idleTimeout: Duration?, retryInterval: Duration = AutoLockMachine.defaultRetryInterval) {
        self.idleTimeout = idleTimeout
        self.retryInterval = retryInterval
    }

    public func handle(_ event: AutoLockEvent, in state: AutoLockState, at now: Date) -> AutoLockTransition {
        // Ein gesperrter Ordner reagiert auf nichts ausser dem Entsperren.
        guard state.isUnlocked || event == .unlocked else {
            return AutoLockTransition(state: state, actions: [])
        }

        var next = state
        switch event {
        case .unlocked:
            // Finder öffnet den Ordner direkt nach dem Entsperren, er gilt also als sichtbar.
            var fresh = AutoLockState()
            fresh.isUnlocked = true
            fresh.isVisibleInFinder = true
            return AutoLockTransition(state: fresh, actions: [])
        case .lockSucceeded:
            return AutoLockTransition(state: AutoLockState(), actions: [])
        case .finderVisibilityChanged(let isVisible):
            next.isVisibleInFinder = isVisible
            return usageChanged(next, at: now)
        case .openFilesChecked(let hasOpenFiles):
            next.hasOpenFiles = hasOpenFiles
            return usageChanged(next, at: now)
        case .timerTick:
            return tick(next, at: now)
        case .systemWillSleep:
            return requestLock(.systemSleep, in: next)
        case .screenLocked:
            return requestLock(.screenLock, in: next)
        case .sessionEnding:
            return requestLock(.sessionEnd, in: next)
        case .manualLock:
            return requestLock(.manual, in: next)
        case .lockFailed:
            guard next.pendingLock != nil else {
                return AutoLockTransition(state: next, actions: [])
            }
            return AutoLockTransition(state: next, actions: [.scheduleCheck(at: now.advanced(by: retryInterval))])
        }
    }

    private func requestLock(_ reason: LockReason, in state: AutoLockState) -> AutoLockTransition {
        var next = state
        next.pendingLock = reason
        return AutoLockTransition(state: next, actions: [.lockNow(reason: reason)])
    }

    /// Sichtbarkeit oder offene Dateien haben sich geändert.
    private func usageChanged(_ state: AutoLockState, at now: Date) -> AutoLockTransition {
        var next = state
        if next.isInUse {
            next.idleSince = nil
            if next.pendingLock?.isCancellable == true {
                next.pendingLock = nil
            }
            // Offene Dateien meldet niemand von selbst. Solange Finder den Ordner nicht zeigt,
            // muss die Prüfung deshalb wiederholt werden.
            let needsPolling = !next.isVisibleInFinder && next.pendingLock == nil
            let actions: [AutoLockAction] = needsPolling ? [.scheduleCheck(at: now.advanced(by: retryInterval))] : []
            return AutoLockTransition(state: next, actions: actions)
        }
        if next.idleSince == nil {
            next.idleSince = now
        }
        return AutoLockTransition(state: next, actions: scheduleForDeadline(in: next, at: now))
    }

    private func tick(_ state: AutoLockState, at now: Date) -> AutoLockTransition {
        if let pending = state.pendingLock {
            return AutoLockTransition(state: state, actions: [.lockNow(reason: pending)])
        }
        guard let deadline = idleDeadline(in: state), now >= deadline else {
            return AutoLockTransition(state: state, actions: scheduleForDeadline(in: state, at: now))
        }
        return requestLock(.idleTimeout, in: state)
    }

    /// Zeitpunkt, an dem die Frist abläuft. `nil`, wenn der Ordner benutzt wird oder die Frist aus ist.
    private func idleDeadline(in state: AutoLockState) -> Date? {
        guard let idleTimeout, let idleSince = state.idleSince else { return nil }
        return idleSince.advanced(by: idleTimeout)
    }

    /// Bestellt die Prüfung zum Ablauf der Frist, solange keine andere Sperre ansteht.
    private func scheduleForDeadline(in state: AutoLockState, at now: Date) -> [AutoLockAction] {
        guard state.pendingLock == nil, let deadline = idleDeadline(in: state) else { return [] }
        return [.scheduleCheck(at: max(deadline, now))]
    }
}
