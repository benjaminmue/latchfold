import AppKit
import FinderSync
import LatchFoldAppKit
import LatchFoldCore
import LatchFoldCrypto
import os

/// Verbindet den Dienst mit den Fenstern. Entschieden wird im Dienst (`route`), hier wird
/// nur gezeigt, was er entschieden hat.
@MainActor
final class AppController {
    private let service: FolderService
    private let windows = WindowCoordinator()
    private let biometry = LocalBiometry()
    private let system = SystemIntegration()
    private let updater = SparkleUpdater()
    private let requests: AsyncStream<IncomingRequest>
    private let incoming: AsyncStream<IncomingRequest>.Continuation
    private var observers: SystemObservers?
    private static let log = Logger(subsystem: "ch.bebamu.latchfold", category: "app")

    init(locations: StorageLocations) {
        service = FolderService(environment: .live(
            locations: locations,
            touchIDKeys: Self.touchIDKeys(for:),
            finderEventsAvailable: { FIFinderSyncController.isExtensionEnabled },
            publish: { $0.post() },
            refreshFinder: { paths in
                Task { @MainActor in paths.forEach(NSWorkspace.shared.noteFileSystemChanged) }
            }
        ))
        (requests, incoming) = AsyncStream.makeStream(of: IncomingRequest.self)
    }

    /// Schlüssel für Touch ID, sofern dieser Mac eine Secure Enclave und einen Sensor mit
    /// hinterlegtem Finger hat. Der Text erscheint im Dialog hinter "LatchFold möchte".
    private nonisolated static func touchIDKeys(for folderName: String) -> (any KeyAgreementKeyProvider)? {
        guard SecureEnclaveKeyProvider.isAvailable, LocalBiometry().isAvailable else { return nil }
        return SecureEnclaveKeyProvider(
            protection: .currentBiometry, localizedReason: loc("touchid.reason.unlock", folderName)
        )
    }

    /// Räumt unterbrochene Vorgänge auf, lädt die Konfiguration und arbeitet danach die
    /// Anfragen der Reihe nach ab. Was vorher eintrifft, wartet in der Schlange.
    func start(showSettings: Bool) {
        if showSettings {
            submit(.launch)
        }
        Task {
            do {
                for report in try await service.start() {
                    Self.logFailure("recovered operation", detail: String(describing: report.outcome))
                    // Die zwei Ausgänge, bei denen der Benutzer selbst etwas tun muss.
                    switch report.outcome {
                    case .originalChanged(let original):
                        showAlert(
                            title: loc("recovery.originalChanged.title"),
                            text: loc("recovery.originalChanged.text", original)
                        )
                    case .originalRemains(let folder, let remainder):
                        showAlert(
                            title: loc("recovery.originalRemains.title"),
                            text: loc(
                                "recovery.originalRemains.text", (folder as NSString).lastPathComponent, remainder
                            )
                        )
                    default:
                        break
                    }
                }
            } catch {
                showUnreadableConfiguration(error)
                return
            }
            observers = SystemObservers(service: service)
            updater.start(automaticChecks: await service.settings().checkForUpdatesAutomatically)
            for await request in requests {
                await present(service.route(request))
            }
        }
    }

    func submit(_ request: IncomingRequest) {
        incoming.yield(request)
    }

    func lockEverything() async {
        observers?.stop()
        await service.handle(.sessionEnding)
    }

    private func present(_ presentation: Presentation) async {
        #if DEBUG
            EndToEndHook.record(presentation)
        #endif
        switch presentation {
        case .firstRun: showFirstRun()
        case .settings: await showSettings()
        case .lockWizard(let folder): await showLockWizard(for: folder)
        case .folderPanel(let purpose, let folder): await showPanel(purpose, for: folder)
        case .lockNow(let folderID): await lockNow(folderID)
        case .reveal(let url): NSWorkspace.shared.open(url)
        case .rejected(let rejection):
            // Kein Dialog: sonst könnte jede Website Fenster von LatchFold auslösen.
            Self.log.notice("request rejected: \(String(describing: rejection), privacy: .public)")
        }
    }

    private func showFirstRun() {
        let model = FirstRunModel(service: service, system: system)
        windows.show("first-run", title: loc("firstRun.windowTitle")) {
            FirstRunView(model: model) { [windows] in windows.close("first-run") }
        }
    }

    private func showSettings() async {
        let model = SettingsModel(service: service, biometry: biometry, updates: updater)
        await model.load()
        windows.show("settings", title: loc("settings.windowTitle"), resizable: true, onClose: model.lock) {
            SettingsView(model: model)
        }
        #if DEBUG
            EndToEndWindowCheck.runIfRequested(model: model, window: windows.window("settings"))
        #endif
    }

    private func showLockWizard(for folder: URL) async {
        let identifier = "lock:" + folder.path
        let model = LockWizardModel(folder: folder, advice: await service.advice(forLocking: folder), service: service)
        windows.show(
            identifier, title: loc("wizard.windowTitle"), canClose: { !model.isBusy }
        ) {
            LockWizardView(model: model) { [windows] in windows.close(identifier) }
        }
    }

    private func showPanel(_ purpose: FolderPurpose, for folder: FolderSummary) async {
        let identifier = "folder:" + folder.id.uuidString
        let model = FolderPanelModel(
            purpose: purpose, folder: folder,
            offersTouchID: await service.offersTouchID(for: folder.id), service: service
        )
        windows.show(
            identifier, title: loc("panel.windowTitle"), canClose: { !model.isBusy }
        ) {
            FolderPanelView(model: model) { [windows] in windows.close(identifier) }
        }
    }

    /// "Jetzt sperren" aus dem Finder. Geht es nicht, erfährt der Benutzer, welches Programm
    /// noch etwas offen hält. Erzwungen wird nichts.
    private func lockNow(_ folderID: UUID) async {
        do {
            switch try await service.lockNow(folder: folderID) {
            case .locked:
                break
            case .lockedWithReplacedVolume:
                showAlert(title: loc("lockNow.replaced.title"), text: loc("lockNow.replaced.text"))
            case .inUse(let processNames):
                showAlert(
                    title: loc("lockNow.inUse.title"),
                    text: processNames.isEmpty
                        ? loc("lockNow.inUse.unknown")
                        : loc("lockNow.inUse.text", processNames.joined(separator: ", "))
                )
            }
        } catch {
            Self.logFailure("lock now failed: \(type(of: error))", detail: String(describing: error))
        }
    }

    /// Ohne lesbare Konfiguration kennt LatchFold weder Ordner noch Zähler. Die Pakete selbst
    /// sind davon nicht betroffen.
    private func showUnreadableConfiguration(_ error: any Error) {
        Self.logFailure("configuration unreadable: \(type(of: error))", detail: String(describing: error))
        showAlert(title: loc("config.unreadable.title"), text: loc("config.unreadable.text"))
        NSApp.terminate(nil)
    }

    /// Schreibt einen Fehler ins Protokoll des Systems. Was geschah, ist öffentlich lesbar. Die
    /// Einzelheiten können den Pfad eines geschützten Ordners nennen und sind deshalb privat:
    /// das System zeigt sie nur auf diesem Mac, und nur, wenn private Protokolldaten
    /// eingeschaltet sind.
    private static func logFailure(_ event: String, detail: String) {
        log.notice("\(event, privacy: .public): \(detail, privacy: .private)")
    }

    private func showAlert(title: String, text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        if NSApp.windows.allSatisfy({ !$0.isVisible }) {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
