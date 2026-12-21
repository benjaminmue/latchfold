#if DEBUG
    import AppKit
    import LatchFoldAppKit
    import LatchFoldEngine
    import SwiftUI

    /// Zeichnet jedes Fenster der App in eine PNG-Datei, ohne etwas auf dem Bildschirm zu zeigen.
    /// Für die Sichtprüfung der Oberfläche durch `scripts/e2e-check.sh --snapshots`. Nur im
    /// Debug-Build und nur mit der eigenen Ablage des Prüfhakens.
    @MainActor
    enum EndToEndSnapshots {
        /// Finder-Erweiterung und Anmeldeobjekt bleiben bei der Sichtprüfung unberührt.
        private final class InertSystem: SystemIntegrating {
            let isFinderExtensionEnabled = false
            func showFinderExtensionSettings() {}
            func registerLoginItem() throws {}
        }

        static func run(service: FolderService, workFolder: URL, password: String) async throws -> String {
            let output = workFolder.appendingPathComponent("snapshots", isDirectory: true)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            var count = 0
            func capture(_ name: String, _ view: some View) async {
                count += 1
                await write(view, to: output.appendingPathComponent(String(format: "%02d-%@.png", count, name)))
            }

            let firstRun = FirstRunModel(service: service, system: InertSystem())
            firstRun.input.password = password
            firstRun.input.confirmation = password
            await capture("first-run-password", FirstRunView(model: firstRun) {})
            await firstRun.savePassword()
            await capture("first-run-extension", FirstRunView(model: firstRun) {})

            let folder = workFolder.appendingPathComponent("Projects/Tax 2026", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("sample".utf8).write(to: folder.appendingPathComponent("a.txt"))
            let synced = LockAdvice(syncService: .iCloudDrive, needsFolderAccessPrompt: true, touchIDAvailable: true)
            let refused = LockWizardModel(folder: folder, advice: synced, service: service)
            await capture("wizard-refused-synced", LockWizardView(model: refused) {})
            let advice = LockAdvice(syncService: nil, needsFolderAccessPrompt: true, touchIDAvailable: true)
            let wizard = LockWizardModel(folder: folder, advice: advice, service: service)
            await capture("wizard-notice", LockWizardView(model: wizard) {})
            await wizard.advance()
            wizard.input.password = password
            wizard.input.confirmation = password + "x"
            await capture("wizard-password", LockWizardView(model: wizard) {})
            wizard.input.confirmation = password
            await wizard.advance()
            wizard.savedInPasswordManager = true
            await capture("wizard-acknowledgement", LockWizardView(model: wizard) {})
            wizard.allowTouchID = false
            await wizard.advance()
            wizard.storedRecoveryCodes = true
            await capture("wizard-recovery-codes", LockWizardView(model: wizard) {})
            await wizard.advance()
            await capture("wizard-done", LockWizardView(model: wizard) {})

            guard let locked = await service.folders().first else { return "locking failed: \(wizard.step)" }
            let panel = FolderPanelModel(purpose: .open, folder: locked, offersTouchID: true, service: service)
            await capture("panel-unlock", FolderPanelView(model: panel) {})
            panel.password = password + " wrong"
            await panel.submit()
            await capture("panel-wrong-password", FolderPanelView(model: panel) {})
            // Das Volume von aussen löschen, wie "Volume löschen" im Finder es tut: die Warnung
            // erscheint beim nächsten Entsperren, und erst die Bestätigung öffnet.
            panel.password = password
            await panel.submit()
            let erase = Command(
                executable: "/usr/sbin/diskutil", arguments: ["eraseVolume", "APFS", "Erased", locked.path]
            )
            _ = try ProcessCommandRunner().run(erase)
            _ = try await service.lockNow(folder: locked.id)
            let replaced = FolderPanelModel(purpose: .open, folder: locked, offersTouchID: false, service: service)
            replaced.password = password
            await replaced.submit()
            await capture("panel-replaced-volume", FolderPanelView(model: replaced) {})
            await replaced.openReplacedVolume()
            _ = try await service.lockNow(folder: locked.id)
            guard replaced.openedFolder != nil else { return "the replaced volume did not open: \(replaced.phase)" }

            let remove = FolderPanelModel(purpose: .removeProtection, folder: locked, offersTouchID: false, service: service)
            remove.usesRecoveryCode = true
            await capture("panel-remove-protection", FolderPanelView(model: remove) {})

            // Fünf falsche Passwörter: die Liste zeigt den Ordner blockiert, mit "Sperre aufheben".
            for _ in 0 ..< 5 {
                _ = try await service.authenticate(folder: locked.id, with: .password(password + " wrong"))
            }
            let settings = SettingsModel(service: service, biometry: LocalBiometry(), updates: SparkleUpdater())
            await settings.load()
            await capture("settings-gate", SettingsView(model: settings))
            settings.gatePassword = password
            await settings.unlock()
            await settings.select(.escalating)
            await settings.select(.custom)
            for section in SettingsModel.Section.allCases {
                settings.section = section
                await capture("settings-" + section.rawValue, SettingsView(model: settings))
            }
            settings.requestUnblock(locked.id)
            if let request = settings.pendingReauthorization {
                await capture("settings-unblock-confirm", ReauthorizationSheet(model: settings, request: request))
            }
            return "wrote \(count) snapshots to \(output.path)"
        }

        /// Hell oder dunkel, je nach `LATCHFOLD_E2E_APPEARANCE=dark`.
        private static var appearance: NSAppearance.Name {
            ProcessInfo.processInfo.environment["LATCHFOLD_E2E_APPEARANCE"] == "dark" ? .darkAqua : .aqua
        }

        private static func write(_ view: some View, to url: URL) async {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
                backing: .buffered, defer: false
            )
            window.appearance = NSAppearance(named: appearance)
            window.contentView = host
            // SwiftUI baut Listen und Tabellen erst nach einem Durchlauf der Ereignisschleife auf.
            try? await Task.sleep(for: .milliseconds(900))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
#endif
