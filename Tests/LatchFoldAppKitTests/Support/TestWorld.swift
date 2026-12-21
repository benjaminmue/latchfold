import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine
import LatchFoldTestSupport
import Testing
@testable import LatchFoldAppKit

enum TestFailure: Error, Equatable {
    case injected
}

/// Veränderbarer Wert, den Attrappen und Test teilen.
final class Shared<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) {
        stored = value
    }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    func update(_ change: (inout Value) -> Void) {
        lock.withLock { change(&stored) }
    }
}

/// Engine ohne Disk-Images: der Inhalt eines "gesperrten" Ordners liegt im Paket unter
/// `data.sparsebundle/content`, "entsperrt" liegt er wieder am Ort des Ordners. Header und
/// Paketaufbau sind die echten.
final class FakeVault: VaultOperating, @unchecked Sendable {
    /// Ordner, deren Aushängen scheitert, als hielte ein Programm eine Datei offen.
    let busyFolders = Shared<Set<String>>([])
    let mounted = Shared<Set<String>>([])
    /// Ordner, deren Volume gelöst ist, während das Gerät des Images noch am System hängt.
    let attachedOnly = Shared<Set<String>>([])
    let lockError = Shared<(any Error)?>(nil)
    /// Das Sperren gelingt, aber vom Original bleibt etwas am versteckten Namen liegen.
    let leavesRemainder = Shared(false)
    let recoveryReports = Shared<[RecoveryReport]>([])
    let relockCount = Shared(0)
    /// Ordner, deren Volume von aussen gelöscht oder neu formatiert wurde.
    let replacedVolumes = Shared<Set<String>>([])

    private func content(of package: VaultPackage) -> URL {
        package.url.appendingPathComponent("data.sparsebundle/content", isDirectory: true)
    }

    func lock(
        folder: URL, header: VaultHeader, folderKey: FolderKey, progress: VaultEngine.ProgressHandler
    ) throws -> VaultPackage {
        if let error = lockError.value { throw error }
        try header.requireOwnKey(folderKey)
        let package = VaultPackage(protecting: folder)
        let files = FileManager.default
        try files.createDirectory(at: content(of: package).deletingLastPathComponent(), withIntermediateDirectories: true)
        try files.moveItem(at: folder, to: content(of: package))
        try package.writeHeader(header)
        if leavesRemainder.value {
            let remainder = folder.deletingLastPathComponent()
                .appendingPathComponent(".\(package.url.lastPathComponent)-original")
            try files.createDirectory(at: remainder, withIntermediateDirectories: false)
            throw VaultError.originalRemains(folder: folder.path, remainder: remainder.path)
        }
        try VaultStep.lockSequence.forEach(progress)
        return package
    }

    func unlock(package: VaultPackage, folderKey: FolderKey, acceptingReplacedVolume: Bool) throws -> URL {
        try package.readHeader().requireOwnKey(folderKey)
        if mounted.value.contains(package.folder.path) { throw VaultError.alreadyUnlocked }
        if replacedVolumes.value.contains(package.folder.path) {
            guard acceptingReplacedVolume else { throw VaultError.volumeReplaced }
            replacedVolumes.update { $0.remove(package.folder.path) }
        }
        attachedOnly.update { $0.remove(package.folder.path) }
        try FileManager.default.moveItem(at: content(of: package), to: package.folder)
        mounted.update { $0.insert(package.folder.path) }
        return package.folder
    }

    /// Wie ein Auswerfen von aussen: der Ordner ist weg. Mit `keepingDevice` hängt das Gerät
    /// des Images weiter am System.
    func unmountExternally(_ package: VaultPackage, keepingDevice: Bool) throws {
        try FileManager.default.moveItem(at: package.folder, to: content(of: package))
        mounted.update { $0.remove(package.folder.path) }
        if keepingDevice {
            attachedOnly.update { $0.insert(package.folder.path) }
        }
    }

    func relock(package: VaultPackage) throws {
        relockCount.update { $0 += 1 }
        guard isUnlocked(package) else { return }
        if busyFolders.value.contains(package.folder.path) { throw DiskImageError.inUse }
        attachedOnly.update { $0.remove(package.folder.path) }
        guard mounted.value.contains(package.folder.path) else { return }
        try FileManager.default.moveItem(at: package.folder, to: content(of: package))
        mounted.update { $0.remove(package.folder.path) }
    }

    func removeProtection(
        package: VaultPackage, folderKey: FolderKey, progress: VaultEngine.ProgressHandler
    ) throws -> URL {
        try package.readHeader().requireOwnKey(folderKey)
        try FileManager.default.moveItem(at: content(of: package), to: package.folder)
        try FileManager.default.removeItem(at: package.url)
        try VaultStep.removeProtectionSequence.forEach(progress)
        return package.folder
    }

    func destroy(package: VaultPackage) throws {
        try FileManager.default.removeItem(at: package.url)
        try? FileManager.default.removeItem(at: package.folder)
        mounted.update { $0.remove(package.folder.path) }
    }

    func isUnlocked(_ package: VaultPackage) -> Bool {
        isMounted(package) || attachedOnly.value.contains(package.folder.path)
    }

    func isMounted(_ package: VaultPackage) -> Bool {
        mounted.value.contains(package.folder.path)
    }

    func hasReplacedVolume(_ package: VaultPackage) -> Bool {
        isMounted(package) && replacedVolumes.value.contains(package.folder.path)
    }

    func recoverPendingOperations() throws -> [RecoveryReport] {
        recoveryReports.value
    }
}

/// Konfiguration im Arbeitsspeicher, die auf Wunsch das Speichern verweigert.
final class FlakyStore: ConfigurationPersisting, @unchecked Sendable {
    let failsOnSave = Shared(false)
    let saveCount = Shared(0)
    private let inner = ConfigurationStore(keys: InMemoryStore(), blobs: InMemoryStore())

    func load() throws -> AppConfiguration {
        try inner.load()
    }

    func save(_ configuration: AppConfiguration) throws {
        if failsOnSave.value { throw TestFailure.injected }
        saveCount.update { $0 += 1 }
        try inner.save(configuration)
    }
}

/// Schlüsselanbieter, dessen Schlüssel sich nicht laden lassen: wie ein abgebrochener
/// Touch-ID-Dialog.
struct CancellingKeyProvider: KeyAgreementKeyProvider {
    func createKey() throws -> Data {
        try SoftwareKeyProvider().createKey()
    }

    func loadKey(blob: Data) throws -> SoftwareKeyProvider.Key {
        throw TestFailure.injected
    }
}

/// Eine vollständige Umgebung in einem temporären Ordner, mit Uhr und Attrappen in der Hand
/// des Tests.
final class TestWorld: @unchecked Sendable {
    static let password = "correct horse battery"
    static let appPassword = "app password 2026"
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    let root: URL
    let home: URL
    let vault = FakeVault()
    let store = FlakyStore()
    let clock = Shared(TestWorld.start)
    let touchID = Shared<(any KeyAgreementKeyProvider)?>(SoftwareKeyProvider())
    let openFiles = Shared<[String: [String]]>([:])
    let finderEvents = Shared(true)
    let broadcasts = Shared<[FolderStateBroadcast]>([])
    /// Pfade, auf die Finder hingewiesen wurde, je Hinweis eine Liste.
    let finderRefreshes = Shared<[[String]]>([])
    let touchIDNames = Shared<[String]>([])
    let service: FolderService

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("latchfold-app-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // In der Schreibweise des Kernels (`/private/var`), in der das Register Pfade führt.
        root = URL(fileURLWithPath: FolderPath.resolved(directory), isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let home = home
        service = FolderService(environment: ServiceEnvironment(
            vault: vault,
            store: store,
            kdf: FakeKeyDerivation(),
            kdfParameters: .argon2idDefault,
            touchIDKeys: { [touchID, touchIDNames] name in
                touchIDNames.update { $0.append(name) }
                return touchID.value
            },
            now: { [clock] in clock.value },
            scanOpenFiles: { [openFiles] folder in
                OpenFilesReport(processNames: openFiles.value[folder.path] ?? [])
            },
            syncDetector: SyncLocationDetector(home: home, domainIdentifier: { _ in nil }, isUbiquitous: { _ in false }),
            home: home,
            finderEventsAvailable: { [finderEvents] in finderEvents.value },
            publish: { [broadcasts] broadcast in broadcasts.update { $0.append(broadcast) } },
            refreshFinder: { [finderRefreshes] paths in finderRefreshes.update { $0.append(paths) } }
        ))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    func advance(by seconds: TimeInterval) {
        clock.update { $0 = $0.addingTimeInterval(seconds) }
    }

    /// Ein gewöhnlicher Ordner mit einer Datei.
    @discardableResult
    func makeFolder(_ name: String = "Tax 2026", in parent: URL? = nil) throws -> URL {
        let folder = (parent ?? home).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("inhalt".utf8).write(to: folder.appendingPathComponent("a.txt"))
        return folder
    }

    /// Richtet die App ein: Start und App-Passwort.
    func setUp() async throws {
        try await service.start()
        try await service.setInitialAppPassword(Self.appPassword, confirmation: Self.appPassword)
    }

    /// Sperrt einen neuen Ordner mit dem Testpasswort.
    @discardableResult
    func lockFolder(
        _ name: String = "Tax 2026", allowTouchID: Bool = true
    ) async throws -> (summary: FolderSummary, codes: [String]) {
        let folder = try makeFolder(name)
        let vault = try await service.makeVault(
            password: Self.password, confirmation: Self.password, folderName: name, allowTouchID: allowTouchID
        )
        return (try await service.lock(folder: folder, vault: vault), vault.recoveryCodes)
    }

    /// Meldet sich mit dem Testpasswort an und verlangt, dass das gelingt.
    func grant(for id: UUID, password: String = TestWorld.password) async throws -> Grant {
        guard case .granted(let grant, _) = try await service.authenticate(folder: id, with: .password(password))
        else { throw TestFailure.injected }
        return grant
    }

    /// Sperrt einen neuen Ordner und entsperrt ihn gleich wieder.
    func unlockedFolder(_ name: String = "Tax 2026") async throws -> FolderSummary {
        let locked = try await lockFolder(name).summary
        _ = try await service.open(grant(for: locked.id))
        return locked
    }

    func package(_ name: String = "Tax 2026") -> VaultPackage {
        VaultPackage(protecting: home.appendingPathComponent(name))
    }

    func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    var lastBroadcast: [String]? {
        broadcasts.value.last?.unlockedPaths
    }
}

final class FakeBiometry: BiometricAuthenticating, @unchecked Sendable {
    let available = Shared(true)
    let succeeds = Shared(true)
    let reasons = Shared<[String]>([])

    var isAvailable: Bool { available.value }

    func authenticate(reason: String) async -> Bool {
        reasons.update { $0.append(reason) }
        return succeeds.value
    }
}

@MainActor
final class FakeSystem: SystemIntegrating {
    var isFinderExtensionEnabled = false
    var loginItemError: (any Error)?
    private(set) var settingsShown = 0
    private(set) var loginItemRegistrations = 0

    func showFinderExtensionSettings() {
        settingsShown += 1
    }

    func registerLoginItem() throws {
        if let loginItemError { throw loginItemError }
        loginItemRegistrations += 1
    }
}

@MainActor
final class FakeUpdater: UpdateChecking {
    var isConfigured = true
    var canCheckForUpdates = true
    var lastCheck: Date?
    var statusChanged: (@MainActor () -> Void)?
    private(set) var automaticChecks: [Bool] = []
    private(set) var checks = 0

    func setAutomaticChecks(_ enabled: Bool) {
        automaticChecks.append(enabled)
    }

    /// Wie der echte Updater: während der Suche lässt sich keine zweite beginnen.
    func checkForUpdates() {
        checks += 1
        canCheckForUpdates = false
    }

    /// Die Suche ist zu Ende, der Updater meldet seinen neuen Stand.
    func finishCheck(at date: Date) {
        lastCheck = date
        canCheckForUpdates = true
        statusChanged?()
    }
}
