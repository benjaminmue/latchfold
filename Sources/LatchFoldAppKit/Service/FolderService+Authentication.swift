import Foundation
import LatchFoldCore
import LatchFoldEngine

/// Womit sich jemand gegenüber einem Ordner ausweist.
public enum Credential: Equatable, Sendable {
    case password(String)
    case recoveryCode(String)
    case touchID
}

/// Beleg einer gelungenen Anmeldung an einem Ordner. Trägt dessen Schlüssel und lebt nur im
/// Arbeitsspeicher, bis die eine Aktion ausgeführt ist, für die er geholt wurde.
public struct Grant: Equatable, Sendable {
    public let folderID: UUID
    let folderKey: FolderKey
}

public enum AuthenticationResult: Equatable, Sendable {
    /// `recoveryCodesLeft` ist gesetzt, wenn ein Wiederherstellungscode verbraucht wurde.
    case granted(Grant, recoveryCodesLeft: Int?)
    /// Falsches Passwort oder falscher Code. Der Versuch ist gezählt.
    case wrongSecret(remainingAttempts: Int)
    /// Die Eingabe hat nicht die Form eines Wiederherstellungscodes. Nicht gezählt.
    case invalidRecoveryCode
    case blocked(until: Date, failures: Int)
    /// Die Schwelle zum Vernichten war erreicht. Den Ordner gibt es nicht mehr.
    case destroyed
    /// Touch ID abgebrochen oder der Slot ist ungültig. Nicht gezählt, das Passwort bleibt der Weg.
    case touchIDFailed
}

extension FolderService {
    /// Ob das Entsperr-Panel Touch ID anbietet: der Ordner hat einen Slot, und Touch ID ist nutzbar.
    public func offersTouchID(for id: UUID) -> Bool {
        guard let folder = configuration.registry.folder(withID: id),
              (try? package(of: folder).readHeader())?.touchID != nil
        else { return false }
        return environment.touchIDKeys(folder.displayName) != nil
    }

    /// Prüft Passwort, Wiederherstellungscode oder Touch ID gegen einen Ordner.
    ///
    /// Vor jedem Versuch steht die Regel für Fehlversuche: während einer Sperre wird gar nicht
    /// erst geprüft. Ein Fehlversuch ist gespeichert, bevor das Ergebnis zurückgeht.
    public func authenticate(folder id: UUID, with credential: Credential) throws -> AuthenticationResult {
        let folder = try requireFolder(id)
        let package = try requirePackage(folder)
        let policy = configuration.settings.lockoutPolicy

        switch policy.transition(from: folder.lockout, on: .timeCheck, at: environment.now()).decision {
        case .locked(let until):
            return .blocked(until: until, failures: folder.lockout.totalFailures)
        case .destroy:
            try destroy(folder, package)
            return .destroyed
        case .allowed:
            break
        }

        do {
            let (folderKey, recoveryCodesLeft) = try openSlot(of: package, named: folder.displayName, with: credential)
            if folder.lockout != LockoutState() {
                try updateFolder(id) { $0.lockout = LockoutState() }
            }
            return .granted(Grant(folderID: id, folderKey: folderKey), recoveryCodesLeft: recoveryCodesLeft)
        } catch VaultHeaderError.wrongPassword, VaultHeaderError.wrongRecoveryCode {
            return try recordFailure(for: folder, package, policy: policy)
        } catch is RecoveryCodeError {
            return .invalidRecoveryCode
        } catch where credential == .touchID {
            return .touchIDFailed
        }
    }

    private func openSlot(
        of package: VaultPackage, named name: String, with credential: Credential
    ) throws -> (FolderKey, Int?) {
        switch credential {
        case .password(let password):
            return (try package.readHeader().unlock(password: password, kdf: environment.kdf), nil)
        case .recoveryCode(let code):
            // Der verbrauchte Code verschwindet sofort aus dem Header auf der Disk.
            return try package.updateHeader { header in
                let folderKey = try header.unlock(recoveryCode: code, kdf: environment.kdf)
                return (folderKey, header.remainingRecoveryCodes)
            }
        case .touchID:
            guard let keys = environment.touchIDKeys(name) else {
                throw FolderServiceError.touchIDUnavailable
            }
            return (try package.readHeader().unlockWithTouchID(keys: keys), nil)
        }
    }

    private func recordFailure(
        for folder: RegisteredFolder, _ package: VaultPackage, policy: LockoutPolicy
    ) throws -> AuthenticationResult {
        let transition = policy.transition(from: folder.lockout, on: .failedAttempt, at: environment.now())
        try updateFolder(folder.id) { $0.lockout = transition.state }
        switch transition.decision {
        case .allowed(let remainingAttempts):
            return .wrongSecret(remainingAttempts: remainingAttempts)
        case .locked(let until):
            return .blocked(until: until, failures: transition.state.totalFailures)
        case .destroy:
            try destroy(folder, package)
            return .destroyed
        }
    }

    /// Hebt die Sperre nach Fehlversuchen auf. Der Ordner bleibt gesperrt: geöffnet wird er
    /// weiterhin nur mit seinem Passwort, einem Wiederherstellungscode oder Touch ID.
    ///
    /// Der Aufrufer hat vorher das App-Passwort oder Touch ID verlangt, das prüfen die
    /// Einstellungen. Zurückgesetzt wird der ganze Zählerstand, auch der Gesamtzähler für das
    /// Vernichten: wer die Einstellungen öffnen kann, könnte die Schwelle zum Vernichten dort
    /// ohnehin ausschalten, ein stehen gelassener Gesamtzähler schützte also nichts. Bliebe
    /// dagegen die erreichte Stufe stehen, führte der nächste Tippfehler gleich in die längere
    /// Sperre, obwohl der Besitzer sie eben aufgehoben hat.
    public func liftBlock(folder id: UUID) throws {
        let folder = try requireFolder(id)
        guard folder.lockout != LockoutState() else { return }
        try updateFolder(id) { $0.lockout = LockoutState() }
        Self.log.notice("block lifted for folder \(id, privacy: .public) from the settings")
    }

    /// Vernichtet den Ordner und streicht ihn aus dem Register.
    private func destroy(_ folder: RegisteredFolder, _ package: VaultPackage) throws {
        try environment.vault.destroy(package: package)
        try unregister(folder.id)
    }

    func unregister(_ id: UUID) throws {
        let path = try requireFolder(id).path
        try commit { _ = try $0.registry.remove(id) }
        endTracking(id)
        announceChange(at: path)
    }
}
