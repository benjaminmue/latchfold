import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine

/// Was von aussen bei der App ankommt.
public enum IncomingRequest: Equatable, Sendable {
    /// Der Benutzer hat LatchFold selbst gestartet oder erneut geöffnet.
    case launch
    /// Eine URL mit dem Schema `latchfold`. Nicht vertrauenswürdig: jede Website kann sie öffnen.
    case url(URL)
    /// Ein Paket, im Finder doppelt geklickt.
    case file(URL)
}

/// Wofür das Panel eines Ordners nach Passwort oder Touch ID fragt.
public enum FolderPurpose: Equatable, Sendable, CaseIterable {
    case open
    case changePassword
    case newRecoveryCodes
    case removeProtection
}

public enum RequestRejection: Error, Equatable, Sendable {
    /// Keine URL in der Form, die die Erweiterung schreibt.
    case malformedURL
    case relativePath
    /// Der Pfad enthält `.`, `..`, leere Teile oder ein Nullzeichen.
    case pathNotStandardized
    case notADirectory
    /// Systemordner, der Benutzerordner selbst oder die Library.
    case forbiddenLocation
    case alreadyProtected
    /// Der Ordner liegt in einem entsperrten LatchFold-Ordner.
    case insideProtectedFolder
    case notRegistered
    case notUnlocked
    case offline
    case notAPackage
}

/// Was die App auf eine Anfrage hin zeigt oder tut.
public enum Presentation: Equatable, Sendable {
    case firstRun
    case settings
    case lockWizard(folder: URL)
    /// Das Panel, das zuerst Passwort oder Touch ID verlangt.
    case folderPanel(FolderPurpose, folder: FolderSummary)
    case lockNow(folderID: UUID)
    /// Der Ordner ist schon entsperrt: nur im Finder öffnen.
    case reveal(URL)
    /// Abgelehnt. Die App zeigt dazu nichts, damit eine Website keine Dialoge auslösen kann.
    case rejected(RequestRejection)
}

extension FolderService {
    /// Entscheidet, was auf eine Anfrage hin geschieht. Führt selbst nichts aus und öffnet
    /// nichts: aus einer URL entsteht höchstens ein Fenster, das nach dem Passwort fragt.
    public func route(_ request: IncomingRequest) -> Presentation {
        guard !needsFirstRun else { return .firstRun }
        do {
            return try resolve(request)
        } catch {
            return .rejected(error)
        }
    }

    private func resolve(_ request: IncomingRequest) throws(RequestRejection) -> Presentation {
        switch request {
        case .launch:
            return .settings
        case .url(let url):
            guard let bridged = BridgeRequest(url: url) else { throw .malformedURL }
            return try route(bridged)
        case .file(let url):
            guard url.isFileURL else { throw .malformedURL }
            let folder = try knownFolder(atPath: Self.canonicalPath(url.path), packagesOnly: true)
            return folder.state == .unlocked
                ? .reveal(URL(fileURLWithPath: folder.path))
                : .folderPanel(.open, folder: folder)
        }
    }

    private func route(_ request: BridgeRequest) throws(RequestRejection) -> Presentation {
        let path = try Self.canonicalPath(request.path)
        switch request.action {
        case .lock:
            return .lockWizard(folder: try lockableFolder(atPath: path))
        case .lockNow:
            let folder = try knownFolder(atPath: path, packagesOnly: false)
            guard folder.state == .unlocked else { throw .notUnlocked }
            return .lockNow(folderID: folder.id)
        case .changePassword:
            return .folderPanel(.changePassword, folder: try knownFolder(atPath: path, packagesOnly: false))
        case .newRecoveryCodes:
            return .folderPanel(.newRecoveryCodes, folder: try knownFolder(atPath: path, packagesOnly: false))
        case .removeProtection:
            return .folderPanel(.removeProtection, folder: try knownFolder(atPath: path, packagesOnly: false))
        }
    }

    /// Ein absoluter Pfad in genau der Schreibweise, die Finder liefert. Alles andere wird
    /// abgelehnt statt bereinigt: wer `..` schickt, ist nicht die Erweiterung.
    static func validatedPath(_ raw: String) throws(RequestRejection) -> String {
        guard raw.hasPrefix("/") else { throw .relativePath }
        let trimmed = raw.count > 1 && raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        let components = trimmed.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        let isClean = trimmed == "/" || components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard isClean, !raw.contains("\0"), raw.utf8.count < Int(PATH_MAX) else {
            throw .pathNotStandardized
        }
        return trimmed
    }

    /// Der geprüfte Pfad in der Schreibweise des Registers. Erst prüfen, dann auflösen: so
    /// gelten die Regeln für verbotene Orte dem Ort, an dem der Ordner wirklich liegt, auch
    /// wenn der Weg dorthin über einen symbolischen Link führt.
    static func canonicalPath(_ raw: String) throws(RequestRejection) -> String {
        FolderPath.canonical(try validatedPath(raw))
    }

    /// Ein gewöhnlicher Ordner, der sich sperren lässt.
    private func lockableFolder(atPath path: String) throws(RequestRejection) -> URL {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType
        guard type == .typeDirectory else { throw .notADirectory }
        guard url.pathExtension != VaultPackage.pathExtension,
              configuration.registry.folder(atPath: path) == nil
        else { throw .alreadyProtected }
        guard !isInsideUnlockedFolder(path) else { throw .insideProtectedFolder }
        guard !isForbidden(path) else { throw .forbiddenLocation }
        return url
    }

    /// Der geschützte Ordner zu einem Pfad: dem Paket oder dem entsperrten Ordner.
    ///
    /// Ein gültiges Paket, das noch nicht im Register steht, wird aufgenommen. Das ist
    /// gefahrlos: ohne sein Passwort lässt sich danach nichts damit tun.
    private func knownFolder(atPath path: String, packagesOnly: Bool) throws(RequestRejection) -> FolderSummary {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let isPackage = url.pathExtension == VaultPackage.pathExtension
        guard isPackage || !packagesOnly else { throw .notAPackage }
        let folderPath = isPackage ? url.deletingPathExtension().path : path
        if let folder = configuration.registry.folder(atPath: folderPath) {
            let summary = summary(of: folder)
            guard summary.state != .offline else { throw .offline }
            return summary
        }
        guard isPackage, let package = try? VaultPackage(url: url) else { throw .notRegistered }
        guard let adopted = try? adopt(package) else { throw .notAPackage }
        return summary(of: adopted)
    }

    private func isInsideUnlockedFolder(_ path: String) -> Bool {
        configuration.registry.folders.contains { autoLockStates[$0.id] != nil && path.hasPrefix($0.path + "/") }
    }

    /// Orte, die LatchFold nie sperrt: die Wurzel, der Benutzerordner und alles darüber, sowie
    /// die Library, in der auch die eigene Konfiguration liegt.
    private func isForbidden(_ path: String) -> Bool {
        let home = FolderPath.canonical(environment.home.path)
        let library = home + "/Library"
        return path == "/" || path == home || home.hasPrefix(path + "/")
            || path == library || path.hasPrefix(library + "/")
    }
}
