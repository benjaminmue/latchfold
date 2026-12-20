import AppKit
import ServiceManagement

// Einstieg der App. LatchFold läuft als Hintergrundprogramm ohne Dock-Symbol (LSUIElement)
// und zeigt nur dann Fenster, wenn der Benutzer etwas von ihm will.

// Für scripts/uninstall-local.sh: das Anmeldeobjekt lässt sich nur aus der App heraus abmelden.
if CommandLine.arguments.contains("--unregister-login-item") {
    try? SMAppService.mainApp.unregister()
    exit(0)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
