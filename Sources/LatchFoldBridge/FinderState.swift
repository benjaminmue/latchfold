import Foundation

/// Was ein Eintrag im Finder aus Sicht von LatchFold ist.
public enum FinderItemKind: Equatable, Sendable {
    /// Gewöhnlicher Ordner, der sich sperren lässt.
    case plainFolder
    /// Paket eines gesperrten Ordners.
    case lockedPackage
    /// Einhängepunkt eines entsperrten Ordners.
    case unlockedFolder
    /// Datei, oder ein Ordner innerhalb eines entsperrten Ordners.
    case other
}

/// Wissen der Finder-Erweiterung: die entsperrten Ordner, wie die App sie gemeldet hat.
/// Daraus folgen Kontextmenü, Badges und die beobachteten Verzeichnisse.
public struct FinderState: Equatable, Sendable {
    /// Endung der Pakete. Muss `VaultPackage.pathExtension` entsprechen, ein Test hält beide gleich.
    public static let packageExtension = "latchfold"
    public static let unlockedBadgeIdentifier = "unlocked"

    public let unlockedPaths: Set<String>

    public init(unlockedPaths: some Sequence<String> = []) {
        self.unlockedPaths = Set(unlockedPaths)
    }

    public func kind(ofPath path: String, isDirectory: Bool) -> FinderItemKind {
        if unlockedPaths.contains(path) { return .unlockedFolder }
        guard isDirectory, unlockedRoot(containing: path) == nil else { return .other }
        return (path as NSString).pathExtension == Self.packageExtension ? .lockedPackage : .plainFolder
    }

    /// Der entsperrte Ordner, in dem `path` liegt oder der es selbst ist.
    public func unlockedRoot(containing path: String) -> String? {
        unlockedPaths.first { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Einträge des Kontextmenüs in fester Reihenfolge.
    public func menuActions(forPath path: String, isDirectory: Bool) -> [BridgeAction] {
        switch kind(ofPath: path, isDirectory: isDirectory) {
        case .plainFolder: [.lock]
        case .lockedPackage: [.changePassword, .newRecoveryCodes, .removeProtection]
        case .unlockedFolder: [.lockNow, .changePassword, .newRecoveryCodes, .removeProtection]
        case .other: []
        }
    }

    /// Ob der Eintrag das Badge "entsperrt" trägt.
    public func badgeIdentifier(forPath path: String) -> String? {
        unlockedPaths.contains(path) ? Self.unlockedBadgeIdentifier : nil
    }

    /// Badges, die nach einer Meldung der App zu setzen sind: jedes entsperrte Verzeichnis
    /// bekommt seines, und was seit `previous` nicht mehr entsperrt ist, verliert es.
    ///
    /// Auch Unverändertes steht darin. Direkt nach dem Einhängen kennt Finder den Eintrag oft
    /// noch nicht und verwirft das Badge, deshalb wird es mit jeder Meldung neu gesetzt.
    public func badgeUpdates(since previous: FinderState) -> [(path: String, identifier: String)] {
        unlockedPaths.sorted().map { ($0, Self.unlockedBadgeIdentifier) }
            + previous.unlockedPaths.subtracting(unlockedPaths).sorted().map { ($0, "") }
    }

    /// Verzeichnisse, die die Erweiterung beobachtet: die Wurzel für das Menü auf beliebigen
    /// Ordnern, dazu jeder Einhängepunkt, weil ein eingehängtes Volume sonst keine Meldungen gibt.
    public var watchedDirectories: [String] {
        ["/"] + unlockedPaths.sorted()
    }

    /// Meldung an die App, wenn Finder ein Verzeichnis zu zeigen beginnt oder aufhört.
    /// `nil` für alles ausserhalb entsperrter Ordner, damit nicht jedes Finder-Fenster meldet.
    public func visibilityMessage(forPath path: String, isVisible: Bool) -> FinderMessage? {
        unlockedRoot(containing: path) == nil ? nil : .visibility(path: path, isVisible: isVisible)
    }
}
