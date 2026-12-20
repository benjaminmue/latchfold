import Foundation

/// Touch ID als reine Freigabe, für die Einstellungen. Die App setzt das mit
/// LocalAuthentication um. Ordner hängen nicht daran: deren Touch-ID-Slot ist ein Schlüssel
/// der Secure Enclave.
public protocol BiometricAuthenticating: Sendable {
    var isAvailable: Bool { get }
    /// Zeigt den Dialog des Systems. `reason` steht darin hinter "LatchFold möchte".
    func authenticate(reason: String) async -> Bool
}

/// Was die Einrichtung vom System braucht: Zustand der Finder-Erweiterung und das Login-Item.
@MainActor
public protocol SystemIntegrating: AnyObject {
    var isFinderExtensionEnabled: Bool { get }
    /// Öffnet in den Systemeinstellungen die Liste der Finder-Erweiterungen.
    func showFinderExtensionSettings()
    /// Lässt LatchFold beim Anmelden starten.
    func registerLoginItem() throws
}

/// Die Suche nach Updates, wie die Einstellungen sie brauchen. Die App setzt das mit Sparkle um.
///
/// Übertragen wird dabei nur die Abfrage des Feeds. Ein Systemprofil sendet LatchFold nie.
@MainActor
public protocol UpdateChecking: AnyObject {
    /// Ob dieser Build einen Update-Feed und einen Schlüssel zum Prüfen der Updates hat.
    /// Dem Prüf-Build und einem Build ohne hinterlegten Schlüssel fehlt beides.
    var isConfigured: Bool { get }
    /// Falsch, solange eine Suche oder eine Installation läuft.
    var canCheckForUpdates: Bool { get }
    /// Wann zuletzt gesucht wurde, von selbst oder auf Wunsch.
    var lastCheck: Date? { get }
    /// Wird gerufen, wenn sich `canCheckForUpdates` oder `lastCheck` geändert haben.
    var statusChanged: (@MainActor () -> Void)? { get set }
    /// Schaltet die wöchentliche Suche ein oder aus.
    func setAutomaticChecks(_ enabled: Bool)
    /// Sucht jetzt. Das Ergebnis zeigt der Updater in seinem eigenen Fenster.
    func checkForUpdates()
}
