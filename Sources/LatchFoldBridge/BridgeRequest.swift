import Foundation

/// Was die Finder-Erweiterung von der App verlangen kann. Der Rohwert ist der Host der URL.
///
/// Kleinbuchstaben mit Bindestrich: Hosts gelten als gross-/kleinschreibungsneutral, und manche
/// Aufrufer schreiben sie klein.
public enum BridgeAction: String, CaseIterable, Sendable {
    case lock
    case lockNow = "lock-now"
    case changePassword = "change-password"
    case newRecoveryCodes = "new-recovery-codes"
    case removeProtection = "remove-protection"

    /// Schlüssel des Menütitels in `Localizable.strings` der Erweiterung.
    public var titleKey: String {
        "menu.\(rawValue)"
    }
}

/// Ein Auftrag der Erweiterung an die App als URL `latchfold://<aktion>?path=<pfad>`.
///
/// Hier wird nur die Form geprüft. Jede Website und jede App kann eine solche URL öffnen:
/// ob der Pfad taugt und die Aktion erlaubt ist, entscheidet die App.
public struct BridgeRequest: Equatable, Sendable {
    public static let scheme = "latchfold"
    static let pathParameter = "path"

    public let action: BridgeAction
    public let path: String

    public init(action: BridgeAction, path: String) {
        self.action = action
        self.path = path
    }

    /// Liest eine URL. `nil` bei fremdem Schema, unbekannter Aktion oder allem, was über
    /// Aktion und genau einen Pfad hinausgeht.
    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == Self.scheme,
              let action = BridgeAction(rawValue: components.host?.lowercased() ?? ""),
              components.path.isEmpty, components.user == nil, components.password == nil,
              components.port == nil, components.fragment == nil,
              let items = components.queryItems, items.count == 1,
              items[0].name == Self.pathParameter,
              let path = items[0].value, !path.isEmpty
        else {
            return nil
        }
        self.init(action: action, path: path)
    }

    /// Die URL zum Auftrag. Der Pfad wird prozentkodiert.
    public var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = action.rawValue
        components.queryItems = [URLQueryItem(name: Self.pathParameter, value: path)]
        return components.url
    }
}
