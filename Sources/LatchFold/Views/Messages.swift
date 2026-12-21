import Foundation
import LatchFoldAppKit
import LatchFoldCore
import LatchFoldEngine

/// Texte zu Zuständen und Fehlern. Eine Stelle, damit Assistent, Panel und Einstellungen
/// denselben Fehler gleich benennen.
extension FailureReason {
    var message: String {
        switch self {
        case .inUse:
            loc("failure.inUse")
        case .insufficientSpace(let requiredBytes, let availableBytes):
            loc("failure.insufficientSpace", Format.size(requiredBytes), Format.size(availableBytes))
        case .destinationExists:
            loc("failure.destinationExists")
        case .reservedName(let name):
            loc("failure.reservedName", name)
        case .specialFile(let relativePath):
            loc("failure.specialFile", relativePath)
        case .cannotRemove(let item?, .locked):
            loc("failure.cannotRemove.item.locked", item)
        case .cannotRemove(let item?, .readOnly):
            loc("failure.cannotRemove.item.readOnly", item)
        case .cannotRemove(let item?, .protected):
            loc("failure.cannotRemove.item.protected", item)
        case .cannotRemove(nil, .locked):
            loc("failure.cannotRemove.folder.locked")
        case .cannotRemove(nil, .readOnly):
            loc("failure.cannotRemove.folder.readOnly")
        case .cannotRemove(nil, .protected):
            loc("failure.cannotRemove.folder.protected")
        case .originalRemains(let folderName, let remainder):
            loc("failure.originalRemains", folderName, remainder)
        case .volumeReplaced:
            loc("failure.volumeReplaced")
        case .verificationFailed:
            loc("failure.verificationFailed")
        case .sourceChanged:
            loc("failure.sourceChanged")
        case .notAFolder:
            loc("failure.notAFolder")
        case .passwordTooShort(let minimum):
            loc("password.tooShort", minimum)
        case .passwordMismatch:
            loc("password.mismatch")
        case .offline:
            loc("failure.offline")
        case .syncedLocation(let service):
            service.displayName.map { loc("failure.syncedLocation", $0) } ?? loc("failure.syncedLocation.generic")
        case .other(let detail):
            loc("failure.unexpected", detail)
        }
    }
}

extension FolderState {
    var label: String {
        switch self {
        case .locked: loc("state.locked")
        case .unlocked: loc("state.unlocked")
        case .blocked: loc("state.blocked")
        case .offline: loc("state.offline")
        }
    }
}

extension SyncService {
    /// Name des Dienstes. `nil`, wenn LatchFold nur weiss, dass der Ordner abgeglichen wird.
    var displayName: String? {
        switch self {
        case .iCloudDrive: "iCloud Drive"
        case .dropbox: "Dropbox"
        case .oneDrive: "OneDrive"
        case .googleDrive: "Google Drive"
        case .other: nil
        }
    }
}

enum Format {
    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Uhrzeit, und das Datum dazu, wenn der Zeitpunkt nicht heute ist.
    static func time(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}
