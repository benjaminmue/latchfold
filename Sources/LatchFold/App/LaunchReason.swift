import AppKit

/// Unterscheidet, warum die App gestartet wurde.
enum LaunchReason {
    /// Wahr, wenn der Benutzer die App selbst geöffnet hat. Falsch beim Start als Anmeldeobjekt,
    /// beim Start durch eine URL oder ein Paket und beim Start aus einem Terminal: in diesen
    /// Fällen bleibt LatchFold ohne Fenster im Hintergrund.
    @MainActor static var isUserLaunch: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass, event.eventID == kAEOpenApplication
        else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem
    }
}
