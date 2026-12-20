import Foundation
import LatchFoldCore
import LatchFoldEngine

/// Was der Ordnerdienst von der Engine braucht. Hinter einem Protokoll, damit sich seine Regeln
/// ohne echte Disk-Images prüfen lassen.
public protocol VaultOperating: Sendable {
    func lock(
        folder: URL, header: VaultHeader, folderKey: FolderKey, progress: VaultEngine.ProgressHandler
    ) throws -> VaultPackage
    func unlock(package: VaultPackage, folderKey: FolderKey, acceptingReplacedVolume: Bool) throws -> URL
    func relock(package: VaultPackage) throws
    func removeProtection(
        package: VaultPackage, folderKey: FolderKey, progress: VaultEngine.ProgressHandler
    ) throws -> URL
    func destroy(package: VaultPackage) throws
    /// Der Inhalt ist entschlüsselt erreichbar, eingehängt oder nur als Gerät.
    func isUnlocked(_ package: VaultPackage) -> Bool
    /// Der Ordner ist an seinem Ort eingehängt.
    func isMounted(_ package: VaultPackage) -> Bool
    /// Am Ort des Ordners hängt ein anderes Volume als das beim Sperren angelegte.
    func hasReplacedVolume(_ package: VaultPackage) -> Bool
    func recoverPendingOperations() throws -> [RecoveryReport]
}

extension VaultEngine: VaultOperating {}
