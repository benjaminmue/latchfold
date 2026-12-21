import Foundation
import LatchFoldCore
import LatchFoldEngine

/// Was der Assistent vor dem Sperren eines Ordners wissen muss.
public struct LockAdvice: Equatable, Sendable {
    /// Der Ordner liegt im Bereich eines Cloud-Dienstes. Dann wird er nicht gesperrt.
    public let syncService: SyncService?
    /// macOS fragt beim ersten Zugriff einmal nach der Erlaubnis für diesen Ordner.
    public let needsFolderAccessPrompt: Bool
    public let touchIDAvailable: Bool

    public init(syncService: SyncService?, needsFolderAccessPrompt: Bool, touchIDAvailable: Bool) {
        self.syncService = syncService
        self.needsFolderAccessPrompt = needsFolderAccessPrompt
        self.touchIDAvailable = touchIDAvailable
    }

    /// Ob es vor dem ersten Schritt etwas zu sagen gibt.
    public var hasNotice: Bool {
        needsFolderAccessPrompt
    }
}

/// Header, Schlüssel und Codes eines Ordners, der gleich gesperrt wird. Lebt nur im
/// Arbeitsspeicher, bis der Assistent die Codes gezeigt hat.
public struct PendingVault: Sendable {
    let header: VaultHeader
    let folderKey: FolderKey
    /// Die Wiederherstellungscodes im Klartext. Es gibt sie nur hier.
    public let recoveryCodes: [String]
    public let touchIDEnabled: Bool
}

extension FolderService {
    /// Ordner, für die macOS vor dem ersten Zugriff einer App nachfragt.
    private static let consentFolderNames = ["Documents", "Desktop"]

    public func advice(forLocking folder: URL) -> LockAdvice {
        let needsPrompt = Self.consentFolderNames.contains { name in
            FolderPath.canonical(folder.path)
                .hasPrefix(FolderPath.canonical(environment.home.appendingPathComponent(name).path) + "/")
        }
        return LockAdvice(
            syncService: environment.syncDetector.service(for: folder),
            needsFolderAccessPrompt: needsPrompt,
            touchIDAvailable: environment.touchIDKeys(folder.lastPathComponent) != nil
        )
    }

    /// Erzeugt Ordnerschlüssel, Passwort-Slot und Wiederherstellungscodes. Noch wird nichts
    /// gesperrt: der Assistent zeigt zuerst die Codes.
    ///
    /// Scheitert das Anlegen des Touch-ID-Slots, etwa weil kein Fingerabdruck eingerichtet ist,
    /// entsteht der Ordner ohne ihn.
    public func makeVault(
        password: String, confirmation: String, folderName: String, allowTouchID: Bool
    ) throws -> PendingVault {
        try PasswordPolicy.validate(password, confirmation: confirmation)
        var generator = SystemRandomNumberGenerator()
        let created = try VaultHeader.create(
            password: password, parameters: environment.kdfParameters, kdf: environment.kdf, using: &generator
        )
        var header = created.header
        var touchIDEnabled = false
        if allowTouchID, let keys = environment.touchIDKeys(folderName) {
            touchIDEnabled = (try? header.enableTouchID(folderKey: created.folderKey, keys: keys)) != nil
        }
        return PendingVault(
            header: header, folderKey: created.folderKey,
            recoveryCodes: created.recoveryCodes.map(\.formatted), touchIDEnabled: touchIDEnabled
        )
    }

    /// Sperrt den Ordner und nimmt ihn ins Register auf. Ein Ordner im Bereich eines
    /// Cloud-Dienstes wird abgelehnt, bevor etwas entsteht. Der Assistent lehnt schon beim
    /// Öffnen ab, hier gilt es für jeden Aufrufer.
    ///
    /// Wirft die Engine `VaultError.originalRemains`, ist der Ordner gesperrt und steht danach
    /// im Register. Der Fehler geht trotzdem an den Aufrufer.
    @discardableResult
    public func lock(
        folder: URL, vault: PendingVault, progress: @escaping @Sendable (VaultStep) -> Void = { _ in }
    ) throws -> FolderSummary {
        if let service = environment.syncDetector.service(for: folder) {
            throw FolderServiceError.syncedLocation(service)
        }
        do {
            let package = try environment.vault.lock(
                folder: folder, header: vault.header, folderKey: vault.folderKey, progress: progress
            )
            return summary(of: try register(package, touchIDEnabled: vault.touchIDEnabled))
        } catch VaultError.originalRemains(let original, let remainder) {
            // Das Paket steht und ist vollständig: der Ordner ist gesperrt und gehört ins
            // Register. Gemeldet wird trotzdem, dass vom Original etwas übrig ist.
            try register(VaultPackage(protecting: folder), touchIDEnabled: vault.touchIDEnabled)
            throw VaultError.originalRemains(folder: original, remainder: remainder)
        }
    }

    /// Nimmt ein vorhandenes Paket auf, das noch nicht im Register steht: von einem anderen Mac
    /// kopiert, oder nach dem Verlust der Konfiguration. Der Header muss lesbar sein.
    func adopt(_ package: VaultPackage) throws -> RegisteredFolder {
        if let known = configuration.registry.folder(atPath: package.folder.path) {
            return known
        }
        let header = try package.readHeader()
        return try register(package, touchIDEnabled: header.touchID != nil)
    }
}
