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
