import Foundation
import LatchFoldCore
import LatchFoldEngine

public enum LockNowResult: Equatable, Sendable {
    case locked
    /// Gesperrt, aber das Volume war nicht mehr das beim Sperren angelegte: jemand hat es
    /// gelöscht oder neu formatiert. Was ursprünglich gesperrt war, ist nicht mehr darin.
    case lockedWithReplacedVolume
    /// Programme halten noch etwas offen. Nichts wird erzwungen, LatchFold versucht es weiter.
    case inUse(processNames: [String])
}

extension FolderService {
    /// Entsperrt den Ordner und gibt den Ort zurück, an dem sein Inhalt jetzt liegt.
    ///
    /// Wirft `VaultError.volumeReplaced`, wenn das Volume im Image von aussen gelöscht oder neu
    /// formatiert wurde. Mit `acceptingReplacedVolume` öffnet der Ordner trotzdem: dafür muss
    /// der Benutzer die Warnung bestätigt haben.
    public func open(_ grant: Grant, acceptingReplacedVolume: Bool = false) throws -> URL {
        let folder = try requireFolder(grant.folderID)
        let package = try requirePackage(folder)
        if environment.vault.isMounted(package) {
            return package.folder
        }
        let mountpoint = try environment.vault.unlock(
            package: package, folderKey: grant.folderKey, acceptingReplacedVolume: acceptingReplacedVolume
        )
        beginTracking(folder.id, mountpoint: folder.path, assumeVisible: true)
        try updateFolder(folder.id) { $0.state = .unlocked }
        announceChange(at: folder.path)
        return mountpoint
    }

    /// Sperrt einen entsperrten Ordner sofort. Braucht kein Passwort: sperren darf jeder.
    public func lockNow(folder id: UUID) throws -> LockNowResult {
        let folder = try requireFolder(id)
        guard autoLockStates[id] != nil else {
            throw FolderServiceError.notUnlocked
        }
        // Vor dem Aushängen: danach lässt sich das Volume nicht mehr ansehen.
        let replaced = environment.vault.hasReplacedVolume(package(of: folder))
        send(.manualLock, to: id)
        if autoLockStates[id] == nil {
            return replaced ? .lockedWithReplacedVolume : .locked
        }
        let report = environment.scanOpenFiles(URL(fileURLWithPath: folder.path))
        return .inUse(processNames: report.processNames)
    }

    public func changePassword(_ grant: Grant, to newPassword: String, confirmation: String) throws {
        try PasswordPolicy.validate(newPassword, confirmation: confirmation)
        let package = try requirePackage(requireFolder(grant.folderID))
        var generator = SystemRandomNumberGenerator()
        try package.updateHeader { header in
            try header.replacePassword(
                newPassword, folderKey: grant.folderKey, kdf: environment.kdf, using: &generator
            )
        }
    }

    /// Verwirft alle bisherigen Wiederherstellungscodes und gibt die neuen im Klartext zurück.
    public func regenerateRecoveryCodes(_ grant: Grant) throws -> [String] {
        let package = try requirePackage(requireFolder(grant.folderID))
        var generator = SystemRandomNumberGenerator()
        return try package.updateHeader { header in
            try header.regenerateRecoveryCodes(
                folderKey: grant.folderKey, kdf: environment.kdf, using: &generator
            )
        }.map(\.formatted)
    }

    /// Hebt den Schutz auf. Ein entsperrter Ordner wird dafür zuerst gesperrt, was scheitert,
    /// solange ein Programm etwas darin offen hält.
    @discardableResult
    public func removeProtection(
        _ grant: Grant, progress: @escaping @Sendable (VaultStep) -> Void = { _ in }
    ) throws -> URL {
        let folder = try requireFolder(grant.folderID)
        let package = try requirePackage(folder)
        if environment.vault.isUnlocked(package) {
            try environment.vault.relock(package: package)
        }
        let restored = try environment.vault.removeProtection(
            package: package, folderKey: grant.folderKey, progress: progress
        )
        try unregister(folder.id)
        return restored
    }

    /// Streicht einen nicht erreichbaren Ordner aus der Liste. Das Paket selbst bleibt, wo es ist.
    public func forget(folder id: UUID) throws {
        guard liveState(of: try requireFolder(id)) == .offline else {
            throw FolderServiceError.notOffline
        }
        try unregister(id)
    }
}
