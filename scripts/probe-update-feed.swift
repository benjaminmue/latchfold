// Fragt mit dem echten Sparkle, ob ein App-Bundle einen Feed annimmt und darin ein Update
// findet. Es wird nichts geladen und nichts installiert: gesucht wird wie bei der
// selbständigen Suche, nur ohne Fenster.
//
// Gebraucht von scripts/check-update-feed.sh. Damit ist nicht bloss geprüft, dass die
// Signaturen rechnerisch stimmen, sondern dass der Updater, der in der App steckt, einen
// veränderten oder fremd signierten Feed wirklich ablehnt und den von
// scripts/make-appcast.sh geschriebenen lesen kann.
//
// Schlüssel und Vorgaben (signierter Feed, Bundle-Kennung) liest Sparkle aus dem Info.plist
// des Bundles. Seine Einstellungen schreibt es unter dessen Bundle-Kennung: das Bundle muss
// deshalb eine Kopie mit eigener Kennung sein, nie die installierte App.
//
// Ausgabe: eine Zeile, `update <version>`, `none <grund>` oder `refused <grund>`.
// Exit-Code: 0 = Update gefunden, 1 = Feed gelesen, kein Update, 3 = Feed abgelehnt.
//
// Übersetzen und aufrufen: siehe scripts/check-update-feed.sh
import Foundation
import Sparkle

/// Benutzeroberfläche, die es nicht gibt. Eine Suche ohne Fenster ruft nichts davon auf. Wer
/// doch etwas entscheiden soll, lehnt ab.
final class NoInterface: NSObject, SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        reply(.dismiss)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {}
    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { cancellation() }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() {}
    func showExtractionReceivedProgress(_ progress: Double) {}
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { reply(.dismiss) }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {}
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func dismissUpdateInstallation() {}
    func showUpdateInFocus() {}
}

/// Nimmt das Ergebnis der Suche entgegen und beendet den Prozess damit.
final class Probe: NSObject, SPUUpdaterDelegate {
    let feed: String
    private var found: String?
    private var reason: String?

    init(feed: String) {
        self.feed = feed
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        feed
    }

    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? {
        []
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        found = item.displayVersionString
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        reason = Self.describe(error)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        if let found {
            finish("update \(found)", code: 0)
        }
        // Sparkle meldet "kein Update" und "Feed unbrauchbar" beide als Fehler. Kein Update
        // heisst: der Feed wurde gelesen und geprüft, er enthält nur nichts Neueres.
        let nsError = error.map { $0 as NSError }
        if nsError?.domain == SUSparkleErrorDomain, nsError?.code == Int(SUError.noUpdateError.rawValue) {
            finish("none \(reason ?? "no newer version")", code: 1)
        }
        finish("refused \(error.map(Self.describe) ?? reason ?? "no reason given")", code: 3)
    }

    private static func describe(_ error: any Error) -> String {
        let nsError = error as NSError
        return "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription)".replacingOccurrences(of: "\n", with: " ")
    }
}

func finish(_ line: String, code: Int32) -> Never {
    print(line)
    exit(code)
}

guard CommandLine.arguments.count == 3, let bundle = Bundle(path: CommandLine.arguments[1]) else {
    FileHandle.standardError.write(Data("usage: probe-update-feed <copy of the app bundle> <feed url>\n".utf8))
    exit(2)
}
let probe = Probe(feed: CommandLine.arguments[2])
let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: NoInterface(), delegate: probe)
do {
    try updater.start()
} catch {
    finish("refused start: \(error.localizedDescription)", code: 3)
}
updater.checkForUpdateInformation()
// Antwortet Sparkle nicht, endet die Probe als Fehler und nicht als "kein Update".
DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
    finish("refused no answer within 60 seconds", code: 3)
}
RunLoop.main.run()
