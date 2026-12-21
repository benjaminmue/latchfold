import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine
import os

public enum FolderServiceError: Error, Equatable, Sendable {
    case unknownFolder
    /// Das Paket ist nicht erreichbar, etwa auf einem ausgeworfenen Laufwerk.
    case folderOffline
    case notUnlocked
    /// Nur nicht erreichbare Ordner lassen sich aus der Liste entfernen.
    case notOffline
    case touchIDUnavailable
    case appPasswordAlreadySet
    case appPasswordNotSet
    /// Der Ordner liegt im Bereich eines Cloud-Dienstes und wird deshalb nicht gesperrt.
    case syncedLocation(SyncService)
}

/// Ein geschützter Ordner, wie die Oberfläche ihn zeigt.
public struct FolderSummary: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    /// Ort des Ordners, entsperrt der Einhängepunkt.
    public let path: String
    public let state: FolderState
    /// Bis wann der Ordner nach Fehlversuchen blockiert ist.
    public let blockedUntil: Date?
    /// Fehlversuche seit dem letzten Erfolg.
    public let failedAttempts: Int
    public let touchIDEnabled: Bool
    /// Platz, den das Paket belegt. Nur in der Liste der Einstellungen gefüllt.
    public let sizeBytes: Int64?

    /// Ordner, in dem der geschützte Ordner liegt.
    public var location: String {
        URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    /// Was "Im Finder zeigen" markiert: entsperrt der Ordner, sonst das Paket.
    public var revealURL: URL {
        state == .unlocked ? URL(fileURLWithPath: path) : VaultPackage(protecting: URL(fileURLWithPath: path)).url
    }
}

/// Der eine Ort, der Ordner sperrt, entsperrt und verwaltet.
///
/// Hält Register, Einstellungen und Zähler über die verschlüsselte Konfiguration, prüft jedes
/// Passwort gegen die Regel für Fehlversuche und führt die automatische Sperre. Alle Aufrufe
/// laufen nacheinander auf einer eigenen Warteschlange: ein langer Kopiervorgang blockiert so
/// weder die Oberfläche noch den Thread-Pool, und zwei Vorgänge kommen sich nie in die Quere.
public actor FolderService {
    private let queue = DispatchSerialQueue(label: "ch.bebamu.latchfold.service")

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    static let log = Logger(subsystem: "ch.bebamu.latchfold", category: "service")

    nonisolated let environment: ServiceEnvironment
    var configuration = AppConfiguration()
    /// Zustand der automatischen Sperre je entsperrtem Ordner.
    var autoLockStates: [UUID: AutoLockState] = [:]
    /// Wann die nächste Prüfung eines Ordners fällig ist.
    var dueChecks: [UUID: Date] = [:]
    /// Verzeichnisse eines entsperrten Ordners, die Finder gerade zeigt.
    var visiblePaths: [UUID: Set<String>] = [:]

    public init(environment: ServiceEnvironment) {
        self.environment = environment
    }

    /// Lädt die Konfiguration, räumt nach einem Absturz auf und gleicht das Register mit der
    /// Disk ab. Einmal beim Start aufrufen, vor allem anderen.
    @discardableResult
    public func start() throws -> [RecoveryReport] {
        configuration = try environment.store.load()
        let reports = try environment.vault.recoverPendingOperations()
        reconcile()
        publishState()
        return reports
    }

    /// Alle geschützten Ordner mit aktuellem Zustand und Grösse, nach Name sortiert.
    public func folders() -> [FolderSummary] {
        reconcile()
        return configuration.registry.folders
            .map { summary(of: $0, includingSize: true) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: - Register

    func requireFolder(_ id: UUID) throws -> RegisteredFolder {
        guard let folder = configuration.registry.folder(withID: id) else {
            throw FolderServiceError.unknownFolder
        }
        return folder
    }

    func package(of folder: RegisteredFolder) -> VaultPackage {
        VaultPackage(protecting: URL(fileURLWithPath: folder.path))
    }

    /// Das Paket eines Ordners. Wirft `folderOffline`, wenn es nicht erreichbar ist.
    func requirePackage(_ folder: RegisteredFolder) throws -> VaultPackage {
        let package = package(of: folder)
        guard FileManager.default.fileExists(atPath: package.url.path) else {
            throw FolderServiceError.folderOffline
        }
        return package
    }

    func updateFolder(_ id: UUID, _ change: (inout RegisteredFolder) -> Void) throws {
        try commit { try $0.registry.update(id, change) }
    }

    /// Ändert die Konfiguration und speichert sie. Scheitert die Änderung oder das Speichern,
    /// gilt weiter der alte Stand: der Arbeitsspeicher läuft der Disk nie voraus.
    func commit(_ change: (inout AppConfiguration) throws -> Void) throws {
        var next = configuration
        try change(&next)
        try environment.store.save(next)
        configuration = next
    }

    /// Zustand, wie er jetzt auf der Disk ist. Das Register hält ihn nur für den nächsten Start fest.
    func liveState(of folder: RegisteredFolder) -> FolderState {
        let package = package(of: folder)
        guard FileManager.default.fileExists(atPath: package.url.path) else { return .offline }
        if environment.vault.isUnlocked(package) { return .unlocked }
        return blockedUntil(folder) == nil ? .locked : .blocked
    }

    private func blockedUntil(_ folder: RegisteredFolder) -> Date? {
        guard let until = folder.lockout.lockedUntil, until > environment.now() else { return nil }
        return until
    }

    func summary(of folder: RegisteredFolder, includingSize: Bool = false) -> FolderSummary {
        FolderSummary(
            id: folder.id,
            name: folder.displayName,
            path: folder.path,
            state: liveState(of: folder),
            blockedUntil: blockedUntil(folder),
            failedAttempts: folder.lockout.totalFailures,
            touchIDEnabled: folder.touchIDEnabled,
            sizeBytes: includingSize ? DirectorySize.bytes(at: package(of: folder).url) : nil
        )
    }

    /// Nimmt ein Paket ins Register auf, oder frischt den Eintrag am selben Ort auf.
    @discardableResult
    func register(_ package: VaultPackage, touchIDEnabled: Bool) throws -> RegisteredFolder {
        let bookmark = try? package.url.bookmarkData()
        let path = package.folder.path
        try commit { configuration in
            if let existing = configuration.registry.folder(atPath: path) {
                try configuration.registry.update(existing.id) { folder in
                    folder.bookmark = bookmark
                    folder.touchIDEnabled = touchIDEnabled
                    folder.state = .locked
                }
            } else {
                try configuration.registry.register(RegisteredFolder(
                    displayName: package.displayName, path: path, bookmark: bookmark,
                    touchIDEnabled: touchIDEnabled
                ))
            }
        }
        announceChange(at: path)
        return try requireRegistered(atPath: path)
    }

    private func requireRegistered(atPath path: String) throws -> RegisteredFolder {
        guard let folder = configuration.registry.folder(atPath: path) else {
            throw FolderServiceError.unknownFolder
        }
        return folder
    }

    /// Gleicht jeden Eintrag mit der Disk ab: verschobene Pakete über ihre Bookmark, Zustand
    /// nach einem Neustart, wieder aufgenommene Überwachung entsperrter Ordner.
    func reconcile() {
        var registry = configuration.registry
        for folder in configuration.registry.folders {
            let path = currentPath(of: folder)
            let package = VaultPackage(protecting: URL(fileURLWithPath: path))
            let state = storedState(of: package, previously: folder.state)
            if state == .unlocked, autoLockStates[folder.id] == nil {
                beginTracking(folder.id, mountpoint: path, assumeVisible: false)
            } else if state != .unlocked, autoLockStates[folder.id] != nil {
                // Von aussen ausgehängt, etwa im Festplattendienstprogramm.
                endTracking(folder.id)
                announceChange(at: path)
            }
            guard path != folder.path || state != folder.state else { continue }
            try? registry.update(folder.id) { entry in
                entry.path = path
                entry.displayName = package.displayName
                entry.state = state
            }
        }
        if registry != configuration.registry {
            try? commit { $0.registry = registry }
        }
    }

    /// Der Ort des Ordners in der Schreibweise von `FolderPath.canonical`. Liegt das Paket
    /// nicht mehr am gespeicherten Pfad, zeigt die Bookmark, wohin es verschoben oder wie es
    /// umbenannt wurde. Einträge älterer Versionen, gesperrt über einen symbolischen Link,
    /// kommen so beim Abgleich auf ihren aufgelösten Pfad.
    private func currentPath(of folder: RegisteredFolder) -> String {
        var isStale = false
        guard !FileManager.default.fileExists(atPath: package(of: folder).url.path),
              let bookmark = folder.bookmark,
              let url = try? URL(
                  resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                  bookmarkDataIsStale: &isStale
              ),
              url.pathExtension == VaultPackage.pathExtension
        else {
            return FolderPath.canonical(folder.path)
        }
        return FolderPath.canonical(url.deletingPathExtension().path)
    }

    /// Zustand für das Register. Steht dort noch "entsperrt", ohne dass etwas eingehängt ist,
    /// war ein Neustart dazwischen: dann wird aufgeräumt, das Paket wieder gezeigt.
    private func storedState(of package: VaultPackage, previously: FolderState) -> FolderState {
        guard FileManager.default.fileExists(atPath: package.url.path) else { return .offline }
        if environment.vault.isUnlocked(package) { return .unlocked }
        if previously == .unlocked {
            try? environment.vault.relock(package: package)
        }
        return .locked
    }

    // MARK: - Meldung an Finder und die Erweiterung

    /// Ein Ordner hat seine Gestalt gewechselt: gesperrt, entsperrt oder nicht mehr geschützt.
    ///
    /// Finder bemerkt das von selbst nicht zuverlässig, weil sich nur eine Marke am Paket und
    /// ein Einhängepunkt ändern. Darum bekommt der umgebende Ordner ein neues Änderungsdatum,
    /// Finder wird auf ihn, den Ordner und das Paket hingewiesen, und die Erweiterung erhält
    /// die neue Liste für ihre Badges.
    func announceChange(at folderPath: String) {
        let folder = URL(fileURLWithPath: folderPath)
        let parent = folder.deletingLastPathComponent().path
        try? FileManager.default.setAttributes([.modificationDate: environment.now()], ofItemAtPath: parent)
        environment.refreshFinder([parent, folderPath, VaultPackage(protecting: folder).url.path])
        publishState()
    }

    func publishState() {
        let unlocked = configuration.registry.folders.filter { autoLockStates[$0.id] != nil }.map(\.path)
        environment.publish(FolderStateBroadcast(unlockedPaths: unlocked))
    }
}
