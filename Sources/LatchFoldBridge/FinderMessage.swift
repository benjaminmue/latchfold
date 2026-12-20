import Foundation

/// Meldung der Finder-Erweiterung an die App über eine Distributed Notification.
///
/// Die Sandbox der Erweiterung lässt kein `userInfo` zu. Der Inhalt reist deshalb als Text im
/// Feld `object`. Jeder Prozess des Benutzers kann solche Meldungen senden: sie dürfen nur
/// Fristen der automatischen Sperre beeinflussen, nie etwas öffnen.
public enum FinderMessage: Equatable, Sendable {
    /// Die Erweiterung ist gestartet und will die Liste der entsperrten Ordner.
    case hello
    /// Finder zeigt das Verzeichnis jetzt in einem Fenster, oder in keinem mehr.
    case visibility(path: String, isVisible: Bool)

    public static let notificationName = "ch.bebamu.latchfold.finder"

    private static let helloText = "hello"
    private static let beginPrefix = "begin:"
    private static let endPrefix = "end:"

    public var encoded: String {
        switch self {
        case .hello: Self.helloText
        case .visibility(let path, true): Self.beginPrefix + path
        case .visibility(let path, false): Self.endPrefix + path
        }
    }

    public init?(encoded: String) {
        if encoded == Self.helloText {
            self = .hello
        } else if let path = Self.path(in: encoded, after: Self.beginPrefix) {
            self = .visibility(path: path, isVisible: true)
        } else if let path = Self.path(in: encoded, after: Self.endPrefix) {
            self = .visibility(path: path, isVisible: false)
        } else {
            return nil
        }
    }

    /// Der absolute Pfad hinter dem Präfix, sonst `nil`.
    private static func path(in text: String, after prefix: String) -> String? {
        guard text.hasPrefix(prefix) else { return nil }
        let path = String(text.dropFirst(prefix.count))
        return path.hasPrefix("/") ? path : nil
    }
}

/// Meldung der App an die Erweiterung: welche Ordner gerade entsperrt sind.
///
/// Geht bei jeder Änderung und als Antwort auf `FinderMessage.hello` hinaus. Die Liste ist
/// nicht geheim, `mount` zeigt dasselbe. Schlüsselmaterial gehört nie in diese Meldung.
public struct FolderStateBroadcast: Equatable, Sendable {
    public static let notificationName = "ch.bebamu.latchfold.state"
    private static let unlockedKey = "unlocked"

    public let unlockedPaths: [String]

    public init(unlockedPaths: [String]) {
        self.unlockedPaths = unlockedPaths.sorted()
    }

    public init?(userInfo: [AnyHashable: Any]?) {
        guard let paths = userInfo?[Self.unlockedKey] as? [String] else { return nil }
        self.init(unlockedPaths: paths)
    }

    public var userInfo: [String: [String]] {
        [Self.unlockedKey: unlockedPaths]
    }
}
