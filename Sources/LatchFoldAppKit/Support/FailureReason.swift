import Foundation
import LatchFoldCore
import LatchFoldEngine

/// Warum ein Vorgang gescheitert ist, in der Form, die die Oberfläche in einen Satz übersetzt.
public enum FailureReason: Equatable, Sendable {
    /// Ein Programm hält noch etwas im Ordner offen.
    case inUse
    case insufficientSpace(requiredBytes: Int64, availableBytes: Int64)
    /// Am Ort des Pakets oder des Ordners liegt schon etwas.
    case destinationExists
    /// Im Ordner liegt ein Eintrag mit einem Namen, den macOS auf jedem Volume selbst verwendet.
    case reservedName(String)
    /// Im Ordner liegt eine FIFO, ein Socket oder eine Gerätedatei.
    case specialFile(relativePath: String)
    /// Der Ordner oder ein Eintrag darin liesse sich nach dem Sperren nicht löschen. `item` ist
    /// der Eintrag relativ zum Ordner, `nil` für den Ordner selbst. Es ist nichts verändert.
    case cannotRemove(item: String?, obstacle: RemovalObstacle)
    /// Der Ordner ist gesperrt, aber ein Teil des Originals liess sich nicht löschen und
    /// liegt noch unter `remainder`.
    case originalRemains(folderName: String, remainder: String)
    case verificationFailed
    /// Der Ordner hat sich geändert, während er gesperrt wurde. Er ist unverändert da.
    case sourceChanged
    case notAFolder
    case passwordTooShort(minimum: Int)
    case passwordMismatch
    /// Das Volume im Image wurde von aussen gelöscht oder neu formatiert.
    case volumeReplaced
    /// Das Paket ist nicht erreichbar.
    case offline
    /// Der Ordner liegt im Bereich eines Cloud-Dienstes. LatchFold sperrt dort nicht.
    case syncedLocation(SyncService)
    case other(String)

    public init(_ error: any Error) {
        switch error {
        case DiskImageError.inUse, VaultError.sourceInUse:
            self = .inUse
        case VaultError.insufficientSpace(let required, let available):
            self = .insufficientSpace(requiredBytes: required, availableBytes: available)
        case VaultError.destinationExists, VaultError.mountpointOccupied:
            self = .destinationExists
        case VaultError.reservedName(let name):
            self = .reservedName(name)
        case VaultError.specialFile(let relativePath):
            self = .specialFile(relativePath: relativePath)
        case VaultError.cannotRemoveOriginal(let relativePath, let reason):
            self = .cannotRemove(item: relativePath == "." ? nil : relativePath, obstacle: reason)
        case VaultError.originalRemains(let folder, let remainder):
            self = .originalRemains(folderName: (folder as NSString).lastPathComponent, remainder: remainder)
        case VaultError.volumeReplaced:
            self = .volumeReplaced
        case VaultError.verificationFailed:
            self = .verificationFailed
        case VaultError.sourceChanged:
            self = .sourceChanged
        case VaultError.notAFolder:
            self = .notAFolder
        case PasswordPolicyError.tooShort(let minimum):
            self = .passwordTooShort(minimum: minimum)
        case PasswordPolicyError.mismatch:
            self = .passwordMismatch
        case FolderServiceError.folderOffline:
            self = .offline
        case FolderServiceError.syncedLocation(let service):
            self = .syncedLocation(service)
        default:
            self = .other(String(describing: error))
        }
    }
}
