import AppKit
import ServiceManagement
import Sparkle

// Einstieg der App. LatchFold läuft als Hintergrundprogramm ohne Dock-Symbol (LSUIElement)
// und zeigt nur dann Fenster, wenn der Benutzer etwas von ihm will.

// Für scripts/uninstall-local.sh: das Anmeldeobjekt lässt sich nur aus der App heraus abmelden.
if CommandLine.arguments.contains("--unregister-login-item") {
    try? SMAppService.mainApp.unregister()
    exit(0)
}

// Für scripts/make-dmg.sh: zeigt, dass das Programm aus dem Bundle startet und Sparkle lädt,
// ohne die App zu starten und ohne die Konfiguration anzufassen.
if CommandLine.arguments.contains("--version") {
    let info = Bundle.main.infoDictionary ?? [:]
    let sparkle = Bundle(for: SPUUpdater.self).infoDictionary?["CFBundleShortVersionString"] ?? "?"
    print("LatchFold \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?")), Sparkle \(sparkle)")
    exit(0)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
