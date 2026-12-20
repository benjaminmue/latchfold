import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine

/// Ereignisse des Systems, die jeden entsperrten Ordner sofort sperren.
public enum SystemEvent: Sendable, CaseIterable {
    case willSleep
    case screenLocked
    /// Abmelden, Neustart, Ausschalten oder das Beenden von LatchFold.
    case sessionEnding

    var autoLockEvent: AutoLockEvent {
        switch self {
        case .willSleep: .systemWillSleep
        case .screenLocked: .screenLocked
        case .sessionEnding: .sessionEnding
        }
    }
}

extension FolderService {
    /// Sperrt alle entsperrten Ordner. Wo noch Dateien offen sind, bleibt der Ordner entsperrt
    /// und die Sperre steht an, bis sie gelingt.
    public func handle(_ event: SystemEvent) {
        for id in Array(autoLockStates.keys) {
            send(event.autoLockEvent, to: id)
        }
    }

    /// Verarbeitet eine Meldung der Finder-Erweiterung.
    ///
    /// Jeder Prozess des Benutzers kann solche Meldungen fälschen. Sie verschieben höchstens
    /// die Frist der Nichtbenutzung, die Sperre bei Ruhezustand und Bildschirmsperre nie.
    public func handle(_ message: FinderMessage) {
        switch message {
        case .hello:
            // Nach einem Neustart der Erweiterung ist unbekannt, was Finder zeigt, und ein
            // fehlendes "nicht mehr sichtbar" hielte den Ordner für immer offen. Darum gilt
            // er als nicht sichtbar, bis Finder ihn erneut meldet.
            for id in Array(visiblePaths.keys) {
                setVisiblePaths([], for: id)
            }
            publishState()
        case .visibility(let path, let isVisible):
            guard let id = trackedFolder(containing: path), var paths = visiblePaths[id] else { return }
            if isVisible {
                paths.insert(path)
            } else {
                paths.remove(path)
            }
            setVisiblePaths(paths, for: id)
        }
    }

    /// Führt fällige Prüfungen aus: offene Dateien suchen, dann die Frist auswerten. Die App
    /// ruft das alle paar Sekunden auf.
    public func runDueChecks() {
        finishExternalUnmounts()
        let now = environment.now()
        for id in dueChecks.filter({ $0.value <= now }).keys {
            dueChecks[id] = nil
            guard let folder = configuration.registry.folder(withID: id) else { continue }
            let report = environment.scanOpenFiles(URL(fileURLWithPath: folder.path))
            send(.openFilesChecked(hasOpenFiles: report.hasOpenFiles), to: id)
            send(.timerTick, to: id)
        }
    }

    /// Schliesst die Sperre ab, wenn ein entsperrter Ordner von aussen ausgehängt wurde, etwa
    /// mit "Auswerfen" im Finder. Danach ist alles wie nach "Jetzt sperren": das Gerät des
    /// Images abgehängt, der leere Ordner entfernt, das Paket wieder sichtbar.
    ///
    /// Die App ruft das auf, sobald das System ein ausgehängtes Volume meldet, und zur
    /// Sicherheit mit jeder fälligen Prüfung.
    public func finishExternalUnmounts() {
        for folder in configuration.registry.folders
        where autoLockStates[folder.id] != nil && !environment.vault.isMounted(package(of: folder)) {
            send(.manualLock, to: folder.id)
        }
    }

    /// Beginnt die Überwachung eines entsperrten Ordners.
    ///
    /// - Parameter assumeVisible: Direkt nach dem Entsperren öffnet Finder den Ordner. Bei einem
    ///   Ordner, der beim Start schon eingehängt war, weiss das niemand.
    func beginTracking(_ id: UUID, mountpoint: String, assumeVisible: Bool) {
        autoLockStates[id] = AutoLockState()
        send(.unlocked, to: id)
        visiblePaths[id] = [mountpoint]
        if !assumeVisible || !environment.finderEventsAvailable() {
            setVisiblePaths([], for: id)
        }
    }

    func endTracking(_ id: UUID) {
        autoLockStates[id] = nil
        dueChecks[id] = nil
        visiblePaths[id] = nil
    }

    /// Wertet die Fristen neu aus, nachdem sich die Einstellung geändert hat.
    func rescheduleAutoLock() {
        for id in Array(autoLockStates.keys) {
            send(.finderVisibilityChanged(isVisible: isVisible(id)), to: id)
        }
    }

    /// Gibt ein Ereignis an die Zustandsmaschine und führt aus, was sie verlangt.
    func send(_ event: AutoLockEvent, to id: UUID) {
        let machine = AutoLockMachine(idleTimeout: configuration.settings.idleTimeout)
        var events = [event]
        while !events.isEmpty, let state = autoLockStates[id] {
            let transition = machine.handle(events.removeFirst(), in: state, at: environment.now())
            autoLockStates[id] = transition.state
            for action in transition.actions {
                switch action {
                case .scheduleCheck(let date):
                    dueChecks[id] = date
                case .lockNow:
                    events.append(relock(id) ? .lockSucceeded : .lockFailed)
                }
            }
            if !transition.state.isUnlocked {
                endTracking(id)
                if let folder = configuration.registry.folder(withID: id) {
                    announceChange(at: folder.path)
                }
            }
        }
    }

    /// Hängt den Ordner aus, ohne etwas zu erzwingen. `false`, solange das nicht gelingt.
    private func relock(_ id: UUID) -> Bool {
        guard let folder = configuration.registry.folder(withID: id),
              (try? environment.vault.relock(package: package(of: folder))) != nil
        else { return false }
        try? updateFolder(id) { $0.state = .locked }
        return true
    }

    private func setVisiblePaths(_ paths: Set<String>, for id: UUID) {
        let wasVisible = isVisible(id)
        visiblePaths[id] = paths
        if wasVisible != isVisible(id) {
            send(.finderVisibilityChanged(isVisible: isVisible(id)), to: id)
        }
    }

    /// Ob Finder mindestens ein Verzeichnis des Ordners zeigt.
    private func isVisible(_ id: UUID) -> Bool {
        visiblePaths[id]?.isEmpty == false
    }

    /// Der überwachte Ordner, in dem `path` liegt oder der es selbst ist.
    private func trackedFolder(containing path: String) -> UUID? {
        configuration.registry.folders.first { folder in
            autoLockStates[folder.id] != nil && (path == folder.path || path.hasPrefix(folder.path + "/"))
        }?.id
    }
}
