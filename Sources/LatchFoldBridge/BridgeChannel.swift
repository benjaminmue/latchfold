import Foundation

/// Der Kanal zwischen einer App und ihrer eigenen Finder-Erweiterung.
///
/// Die Namen der Distributed Notifications hängen an der Kennung der App. Der Prüf-Build
/// (`ch.bebamu.latchfold.debug`) spricht so nie mit der installierten App oder deren
/// Erweiterung: eine Meldung des einen käme sonst beim anderen an und würde dort die Liste
/// der entsperrten Ordner ersetzen.
public struct BridgeChannel: Equatable, Sendable {
    /// Endung, die die Kennung der Erweiterung von der Kennung ihrer App unterscheidet.
    static let extensionSuffix = ".finder"
    /// Kennung für ein Programm ohne Bundle, etwa direkt aus dem Build-Ordner gestartet.
    static let unbundledIdentifier = "ch.bebamu.latchfold.unbundled"

    /// Der Kanal dieses Prozesses, ob App oder Erweiterung.
    public static let current = BridgeChannel(bundleIdentifier: Bundle.main.bundleIdentifier)

    /// Kennung der App, zu der der Kanal gehört.
    public let appIdentifier: String

    /// Aus der Kennung der App oder ihrer Erweiterung.
    public init(bundleIdentifier: String?) {
        let identifier = bundleIdentifier ?? Self.unbundledIdentifier
        appIdentifier = identifier.hasSuffix(Self.extensionSuffix)
            ? String(identifier.dropLast(Self.extensionSuffix.count))
            : identifier
    }

    /// Name der Meldungen der Erweiterung an die App (`FinderMessage`).
    public var finderMessageName: Notification.Name {
        Notification.Name(appIdentifier + Self.extensionSuffix)
    }

    /// Name der Meldungen der App an die Erweiterung (`FolderStateBroadcast`).
    public var folderStateName: Notification.Name {
        Notification.Name(appIdentifier + ".state")
    }
}
