import AppKit
import LatchFoldAppKit
import Sparkle

/// Die Update-Suche mit Sparkle.
///
/// Sparkle lädt den Feed von GitHub, prüft dessen Signatur und die des Updates gegen den
/// öffentlichen Schlüssel im Info.plist und tauscht danach das Bundle aus. Übertragen wird
/// nur die Abfrage des Feeds: das Systemprofil ist im Info.plist, in den Einstellungen des
/// Updaters und über die Liste der erlaubten Angaben abgeschaltet.
///
/// Feed und Schlüssel setzt `scripts/build-app.sh` ein. Fehlen sie, wie im Prüf-Build, wird
/// der Updater nie gestartet, und die Einstellungen zeigen, dass dieser Build keine Updates
/// bekommt.
@MainActor
final class SparkleUpdater: NSObject, UpdateChecking {
    /// Abstand der selbständigen Suche: eine Woche.
    private static let checkInterval: TimeInterval = 7 * 24 * 60 * 60

    private var controller: SPUStandardUpdaterController?
    var statusChanged: (@MainActor () -> Void)?

    let isConfigured = ["SUFeedURL", "SUPublicEDKey"].allSatisfy {
        Bundle.main.object(forInfoDictionaryKey: $0) is String
    }

    var canCheckForUpdates: Bool {
        controller?.updater.canCheckForUpdates ?? false
    }

    var lastCheck: Date? {
        controller?.updater.lastUpdateCheckDate
    }

    /// Startet den Updater. Einmal beim Start der App, nachdem die Einstellungen gelesen sind:
    /// so sucht er nie, bevor feststeht, ob der Benutzer die Suche ausgeschaltet hat.
    func start(automaticChecks: Bool) {
        guard isConfigured, controller == nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: self
        )
        let updater = controller.updater
        updater.automaticallyChecksForUpdates = automaticChecks
        updater.updateCheckInterval = Self.checkInterval
        updater.automaticallyDownloadsUpdates = false
        updater.sendsSystemProfile = false
        controller.startUpdater()
        self.controller = controller
        statusChanged?()
    }

    func setAutomaticChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    func checkForUpdates() {
        controller?.updater.checkForUpdates()
    }
}

extension SparkleUpdater: SPUUpdaterDelegate {
    /// Kein Systemprofil, auch wenn die Einstellung des Updaters je verändert würde.
    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? {
        []
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        statusChanged?()
    }
}

// Sparkle ruft dieses Protokoll auf dem Hauptthread, vermerkt das in seinen Headern aber nur
// beim Updater selbst. `@preconcurrency` prüft es zur Laufzeit.
extension SparkleUpdater: @preconcurrency SPUStandardUserDriverDelegate {
    /// LatchFold läuft ohne Dock-Symbol. Findet die wöchentliche Suche etwas, kommt die App
    /// für das Fenster des Updaters nach vorne, sonst läge es unbemerkt hinter allem anderen.
    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Ist das Fenster des Updaters zu und sonst keines offen, verschwindet das Dock-Symbol wieder.
    func standardUserDriverWillFinishUpdateSession() {
        if NSApp.windows.allSatisfy({ !$0.isVisible }) {
            NSApp.setActivationPolicy(.accessory)
        }
        statusChanged?()
    }
}
