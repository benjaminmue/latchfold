import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldAppKit

@MainActor
@Suite struct SettingsModelTests {
    private func opened(
        _ world: TestWorld, biometry: FakeBiometry = FakeBiometry(), updates: FakeUpdater = FakeUpdater()
    ) async throws -> SettingsModel {
        try await world.setUp()
        let model = SettingsModel(service: world.service, biometry: biometry, updates: updates)
        await model.load()
        model.gatePassword = TestWorld.appPassword
        await model.unlock()
        return model
    }

    @Test func staysLockedUntilTheAppPasswordIsRight() async throws {
        let world = try TestWorld()
        try await world.setUp()
        try await world.lockFolder()
        let model = SettingsModel(service: world.service, biometry: FakeBiometry(), updates: FakeUpdater())
        await model.load()
        #expect(model.gate == .locked && model.folders.isEmpty && !model.offersTouchID)

        await model.unlock()
        #expect(model.gate == .locked && model.gateFeedback == .none)
        await model.refreshFolders()
        #expect(model.folders.isEmpty)

        model.gatePassword = "wrong password 1"
        await model.unlock()
        #expect(model.gate == .locked && model.gateFeedback == .wrongPassword(remainingAttempts: 4))
        #expect(model.gatePassword.isEmpty)

        model.gatePassword = TestWorld.appPassword
        await model.unlock()
        #expect(model.gate == .unlocked && model.gateFeedback == .none && !model.isBusy)
        #expect(model.folders.map(\.name) == ["Tax 2026"])

        // Schliessen des Fensters sperrt wieder, leert die Liste und beginnt beim ersten Bereich.
        #expect(model.section == .folders)
        model.section = .security
        model.lock()
        #expect(model.gate == .locked && model.folders.isEmpty && model.section == .folders)
        // Nach dem Schliessen gilt die Sperre wieder: nichts lädt ohne erneute Anmeldung.
        await model.refreshFolders()
        #expect(model.folders.isEmpty)
    }

    @Test func blocksAfterTooManyWrongAppPasswords() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let model = SettingsModel(service: world.service, biometry: FakeBiometry(), updates: FakeUpdater())
        await model.load()
        for _ in 0 ..< 5 {
            model.gatePassword = "wrong password 1"
            await model.unlock()
        }
        #expect(model.gateFeedback == .blocked(until: TestWorld.start.addingTimeInterval(3600)))
        #expect(model.gate == .locked)
    }

    @Test func touchIDOpensTheGateOnlyWhenAllowedAndAvailable() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let biometry = FakeBiometry()
        let model = SettingsModel(service: world.service, biometry: biometry, updates: FakeUpdater())
        await model.load()
        #expect(model.isBiometryAvailable && !model.offersTouchID)
        await model.unlockWithTouchID(reason: "unlock the settings")
        #expect(model.gate == .locked && biometry.reasons.value.isEmpty)

        try await world.service.updateSettings { $0.touchIDForSettings = true }
        await model.load()
        #expect(model.offersTouchID)
        biometry.succeeds.value = false
        await model.unlockWithTouchID(reason: "unlock the settings")
        #expect(model.gate == .locked && model.gateFeedback == .touchIDFailed)

        biometry.succeeds.value = true
        await model.unlockWithTouchID(reason: "unlock the settings")
        #expect(model.gate == .unlocked && model.gateFeedback == .none)
        #expect(biometry.reasons.value == ["unlock the settings", "unlock the settings"])

        biometry.available.value = false
        #expect(!model.offersTouchID && !model.isBiometryAvailable)
    }

    @Test func opensDirectlyWhenNoAppPasswordIsRequired() async throws {
        let world = try TestWorld()
        try await world.setUp()
        try await world.service.updateSettings { $0.requireAppPassword = false }
        try await world.lockFolder()
        let model = SettingsModel(service: world.service, biometry: FakeBiometry(), updates: FakeUpdater())
        await model.load()
        #expect(model.gate == .unlocked && model.folders.count == 1)
    }

    @Test func nothingChangesWhileTheGateIsLocked() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        try FileManager.default.removeItem(at: world.package().url)
        let model = SettingsModel(service: world.service, biometry: FakeBiometry(), updates: FakeUpdater())
        await model.load()

        await model.setIdleLock(enabled: false)
        await model.setRequireAppPassword(false)
        await model.select(.escalating)
        await model.setDestroy(enabled: false, threshold: 3)
        await model.forget(folder.id)
        #expect(await !model.changeAppPassword(current: TestWorld.appPassword, new: Self.newPassword))
        #expect(await world.service.settings() == AppSettings())
        #expect(await world.service.folders().count == 1)
    }

    private static var newPassword: NewPasswordInput {
        var input = NewPasswordInput()
        input.password = "a new password 1"
        input.confirmation = "a new password 1"
        return input
    }

    @Test func forgetsOfflineFoldersAndReportsWhyNot() async throws {
        let world = try TestWorld()
        let model = try await opened(world)
        let kept = try await world.lockFolder("Kept").summary
        let gone = try await world.lockFolder("Gone").summary
        try FileManager.default.removeItem(at: world.package("Gone").url)
        await model.refreshFolders()
        #expect(model.folders.map(\.state) == [.offline, .locked])

        await model.forget(kept.id)
        #expect(model.failure == .other("notOffline") && model.folders.count == 2)
        await model.forget(gone.id)
        #expect(model.folders.map(\.id) == [kept.id])
    }

    @Test func presetsAndStagesShapeThePolicy() async throws {
        let world = try TestWorld()
        let model = try await opened(world)
        #expect(model.preset == .standard)
        #expect(model.stages == [LockoutStageDraft(attempts: 5, amount: 1, unit: .hours)])

        await model.select(.escalating)
        #expect(model.preset == .escalating && model.stages.count == 3)
        #expect(await world.service.settings().lockoutPolicy == .escalating)

        // "Eigene" beginnt bei der eigenen Vorgabe, nicht bei den Stufen von "Eskalierend".
        await model.select(.custom)
        #expect(model.preset == .custom && model.settings.lockoutPolicy == .customDefault)
        #expect(model.stages == [
            LockoutStageDraft(attempts: 3, amount: 15, unit: .minutes),
            LockoutStageDraft(attempts: 3, amount: 1, unit: .hours),
            LockoutStageDraft(attempts: 3, amount: 1, unit: .days),
        ])
        // Noch einmal gewählt bleibt, was eingestellt ist.
        await model.setStage(at: 0, to: LockoutStageDraft(attempts: 3, amount: 10, unit: .minutes))
        await model.select(.custom)
        #expect(model.stages[0] == LockoutStageDraft(attempts: 3, amount: 10, unit: .minutes))

        await model.setStage(at: 1, to: LockoutStageDraft(attempts: 0, amount: -5, unit: .minutes))
        #expect(model.stages[1] == LockoutStageDraft(attempts: 1, amount: 1, unit: .minutes))
        await model.setStage(at: 9, to: LockoutStageDraft(attempts: 3, amount: 10, unit: .minutes))
        #expect(model.stages.count == 3)

        await model.addStage()
        #expect(model.stages.count == 4 && model.stages[3] == model.stages[2])
        await model.removeStage(at: 0)
        await model.removeStage(at: 7)
        #expect(model.stages.count == 3)
        #expect(model.stages[0] == LockoutStageDraft(attempts: 1, amount: 1, unit: .minutes))

        // Zurück von einer Vorgabe kommen die zuletzt eingestellten eigenen Stufen wieder.
        let custom = model.stages
        await model.select(.escalating)
        await model.select(.custom)
        #expect(model.preset == .custom && model.stages == custom)

        await model.select(.standard)
        #expect(model.preset == .standard && model.stages.count == 1)
        await model.removeStage(at: 0)
        #expect(model.stages.count == 1)
        await model.addStage()
        #expect(model.preset == .custom && model.stages.count == 2)

        // Beim nächsten Öffnen entscheidet wieder der Inhalt der Regel.
        await model.load()
        #expect(model.preset == .custom)
    }

    /// Fünf falsche Passwörter: der Ordner ist für eine Stunde blockiert.
    private func blockFolder(in world: TestWorld) async throws -> FolderSummary {
        let folder = try await world.lockFolder().summary
        try await enterWrongPasswords(5, for: folder, in: world)
        return folder
    }

    private func enterWrongPasswords(_ count: Int, for folder: FolderSummary, in world: TestWorld) async throws {
        for _ in 0 ..< count {
            _ = try await world.service.authenticate(folder: folder.id, with: .password("wrong password 1"))
        }
    }

    private func isBlocked(_ folder: FolderSummary, in world: TestWorld) async throws -> Bool {
        if case .blocked = try await world.service.authenticate(folder: folder.id, with: .password(TestWorld.password)) {
            return true
        }
        return false
    }

    /// "Sperre aufheben" in der Liste der Ordner: erst nach erneuter Anmeldung, und der Ordner
    /// bleibt dabei gesperrt.
    @Test func unblockingAFolderNeedsAFreshLogin() async throws {
        let world = try TestWorld()
        let model = try await opened(world)
        let folder = try await blockFolder(in: world)
        await model.refreshFolders()
        let listed = try #require(model.folders.first)
        #expect(listed.state == .blocked && listed.blockedUntil == TestWorld.start.addingTimeInterval(3600))
        #expect(listed.failedAttempts == 5)

        model.requestUnblock(folder.id)
        #expect(model.pendingReauthorization == .unblock(folder: listed))

        // Abgebrochen: nichts ändert sich.
        model.cancelReauthorization()
        #expect(model.pendingReauthorization == nil)
        #expect(try await isBlocked(folder, in: world))

        // Falsches App-Passwort: die Anfrage bleibt offen, der Ordner blockiert.
        model.requestUnblock(folder.id)
        await model.confirmReauthorization(password: "wrong password 1")
        #expect(model.gateFeedback == .wrongPassword(remainingAttempts: 4))
        #expect(model.pendingReauthorization == .unblock(folder: listed))
        #expect(try await isBlocked(folder, in: world))

        await model.confirmReauthorization(password: TestWorld.appPassword)
        #expect(model.pendingReauthorization == nil && model.failure == nil)
        let lifted = try #require(model.folders.first)
        // Die Sperre ist weg, der Ordner aber weder geöffnet noch eingehängt.
        #expect(lifted.state == .locked && lifted.blockedUntil == nil && lifted.failedAttempts == 0)
        #expect(world.vault.mounted.value.isEmpty && !world.exists(world.home.appendingPathComponent("Tax 2026")))
        #expect(world.exists(world.package().url))
        // Der ganze Zählerstand ist zurückgesetzt: wieder fünf Versuche bis zur nächsten Sperre.
        #expect(try await world.service.authenticate(folder: folder.id, with: .password("wrong password 1"))
            == .wrongSecret(remainingAttempts: 4))
        #expect(try await !isBlocked(folder, in: world))
    }

    @Test func unblockingIsOfferedOnlyForBlockedFoldersBehindTheGate() async throws {
        let world = try TestWorld()
        let biometry = FakeBiometry()
        let model = try await opened(world, biometry: biometry)
        let plain = try await world.lockFolder("Plain").summary
        let open = try await world.unlockedFolder("Open")
        await model.refreshFolders()
        for id in [plain.id, open.id, UUID()] {
            model.requestUnblock(id)
            #expect(model.pendingReauthorization == nil)
        }

        let blocked = try await blockFolder(in: world)
        // Die Liste ist noch die alte: ohne den blockierten Zustand gibt es keine Anfrage.
        model.requestUnblock(blocked.id)
        #expect(model.pendingReauthorization == nil)
        await model.refreshFolders()

        // Touch ID bestätigt, wenn sie für die Einstellungen erlaubt ist.
        await model.setTouchIDForSettings(true)
        model.requestUnblock(blocked.id)
        biometry.succeeds.value = false
        await model.confirmReauthorizationWithTouchID(reason: "confirm")
        #expect(model.gateFeedback == .touchIDFailed)
        #expect(try await isBlocked(blocked, in: world))
        biometry.succeeds.value = true
        await model.confirmReauthorizationWithTouchID(reason: "confirm")
        #expect(model.pendingReauthorization == nil)
        #expect(try await !isBlocked(blocked, in: world))

        // Hinter der geschlossenen Sperre gibt es keine Anfrage.
        try await enterWrongPasswords(5, for: blocked, in: world)
        await model.refreshFolders()
        model.lock()
        model.requestUnblock(blocked.id)
        #expect(model.pendingReauthorization == nil)
    }

    /// Mit eingeschaltetem Vernichten beginnt auch der Gesamtzähler neu. Ohne Zählerstand
    /// schreibt das Aufheben nichts.
    @Test func liftingABlockResetsTheWholeCount() async throws {
        let world = try TestWorld()
        try await world.setUp()
        try await world.service.updateSettings { $0.lockoutPolicy = try! LockoutPolicy.standard.withDestroyThreshold(8) }
        let folder = try await world.lockFolder().summary
        let saves = world.store.saveCount.value
        try await world.service.liftBlock(folder: folder.id)
        #expect(world.store.saveCount.value == saves)

        try await enterWrongPasswords(5, for: folder, in: world)
        try await world.service.liftBlock(folder: folder.id)
        // Ohne das Zurücksetzen wäre der achte Fehlversuch insgesamt das Ende des Ordners.
        try await enterWrongPasswords(4, for: folder, in: world)
        #expect(world.exists(world.package().url))
        #expect(try await world.service.authenticate(folder: folder.id, with: .password(TestWorld.password))
            != .destroyed)
        await #expect(throws: FolderServiceError.unknownFolder) {
            try await world.service.liftBlock(folder: UUID())
        }
    }

    /// Gibt es den Ordner beim Bestätigen nicht mehr, wird der Grund gezeigt.
    @Test func unblockingAVanishedFolderReportsWhy() async throws {
        let world = try TestWorld()
        let model = try await opened(world)
        let folder = try await blockFolder(in: world)
        await model.refreshFolders()
        model.requestUnblock(folder.id)
        // Der Ordner verschwindet aus dem Register, während die Anfrage offen ist.
        try FileManager.default.removeItem(at: world.package().url)
        try await world.service.forget(folder: folder.id)
        await model.confirmReauthorization(password: TestWorld.appPassword)
        #expect(model.failure == .other("unknownFolder") && model.pendingReauthorization == nil)
        #expect(model.folders.isEmpty)
    }

    /// Die Felder einer Vorgabe sind bearbeitbar: eine Änderung macht daraus eine eigene Regel
    /// mit genau diesen Werten.
    @Test func editingAPresetTurnsItIntoACustomRule() async throws {
        let world = try TestWorld()
        let model = try await opened(world)
        #expect(model.preset == .standard)

        await model.setStage(at: 0, to: LockoutStageDraft(attempts: 4, amount: 1, unit: .hours))
        #expect(model.preset == .custom)
        #expect(model.stages == [LockoutStageDraft(attempts: 4, amount: 1, unit: .hours)])
        #expect(await world.service.settings().lockoutPolicy.stages == [LockoutStage(attempts: 4, lockout: .seconds(3600))])

        // "Eigene" behält die bearbeiteten Stufen, auch über eine Vorgabe hinweg.
        await model.select(.standard)
        #expect(model.stages == [LockoutStageDraft(attempts: 5, amount: 1, unit: .hours)])
        await model.select(.custom)
        #expect(model.stages == [LockoutStageDraft(attempts: 4, amount: 1, unit: .hours)])

        // Aus "Eskalierend" heraus bleiben die übrigen Stufen, wie sie waren.
        await model.select(.escalating)
        await model.setStage(at: 1, to: LockoutStageDraft(attempts: 5, amount: 30, unit: .minutes))
        #expect(model.preset == .custom)
        #expect(model.stages == [
            LockoutStageDraft(attempts: 5, amount: 1, unit: .hours),
            LockoutStageDraft(attempts: 5, amount: 30, unit: .minutes),
            LockoutStageDraft(attempts: 3, amount: 1, unit: .days),
        ])
        await model.select(.escalating)
        await model.removeStage(at: 2)
        #expect(model.preset == .custom && model.stages.count == 2)

        // Die Schwelle zum Vernichten bleibt beim Bearbeiten der Stufen unberührt.
        await model.setDestroy(enabled: true, threshold: 9)
        await model.confirmReauthorization(password: TestWorld.appPassword)
        await model.select(.standard)
        await model.setStage(at: 0, to: LockoutStageDraft(attempts: 5, amount: 2, unit: .hours))
        #expect(model.preset == .custom && model.destroyThreshold == 9)
    }

    /// Stunden und Tage sind wählbar, gespeichert werden Sekunden.
    @Test func stageDurationsHaveAUnit() async throws {
        let world = try TestWorld()
        let model = try await opened(world)
        await model.select(.custom)
        func seconds(_ index: Int) async -> Int64? {
            await world.service.settings().lockoutPolicy.stages[index].lockout.components.seconds
        }
        await model.setStage(at: 0, to: LockoutStageDraft(attempts: 4, amount: 90, unit: .minutes))
        #expect(await seconds(0) == 5400)
        #expect(model.stages[0] == LockoutStageDraft(attempts: 4, amount: 90, unit: .minutes))
        await model.setStage(at: 0, to: LockoutStageDraft(attempts: 4, amount: 6, unit: .hours))
        #expect(await seconds(0) == 21600 && model.stages[0].unit == .hours && model.stages[0].amount == 6)
        await model.setStage(at: 0, to: LockoutStageDraft(attempts: 4, amount: 3, unit: .days))
        #expect(await seconds(0) == 259_200)
        #expect(model.stages[0] == LockoutStageDraft(attempts: 4, amount: 3, unit: .days))
        // Was in einer grösseren Einheit aufgeht, zeigt sich in ihr.
        await model.setStage(at: 0, to: LockoutStageDraft(attempts: 4, amount: 48, unit: .hours))
        #expect(model.stages[0] == LockoutStageDraft(attempts: 4, amount: 2, unit: .days))
        await model.setStage(at: 0, to: LockoutStageDraft(attempts: 4, amount: 1_000_000, unit: .days))
        #expect(model.stages[0].amount == LockoutStageDraft.maximumAmount)
        #expect(LockoutUnit.allCases.map(\.seconds) == [60, 3600, 86400])
        // Sekundengenaue Regeln aus einer von Hand geänderten Konfiguration: aufgerundete Minuten.
        #expect(LockoutStageDraft(LockoutStage(attempts: 2, lockout: .seconds(61)))
            == LockoutStageDraft(attempts: 2, amount: 2, unit: .minutes))
    }

    /// Das Einschalten von "Ordner vernichten" gilt erst nach erneuter Anmeldung.
    @Test func enablingDestroyNeedsAFreshLogin() async throws {
        let world = try TestWorld()
        let biometry = FakeBiometry()
        let model = try await opened(world, biometry: biometry)
        #expect(model.destroyThreshold == nil)
        await model.confirmReauthorization(password: TestWorld.appPassword)
        await model.confirmReauthorizationWithTouchID(reason: "confirm")
        #expect(model.destroyThreshold == nil)

        await model.setDestroy(enabled: true, threshold: 0)
        #expect(model.pendingReauthorization == .enableDestroy(threshold: 1))
        #expect(await world.service.settings().lockoutPolicy.destroyAfterTotalFailures == nil)
        model.cancelReauthorization()
        #expect(model.pendingReauthorization == nil)

        await model.setDestroy(enabled: true, threshold: SettingsModel.defaultDestroyThreshold)
        await model.confirmReauthorization(password: "wrong password 1")
        #expect(model.gateFeedback == .wrongPassword(remainingAttempts: 4))
        #expect(model.pendingReauthorization != nil && model.destroyThreshold == nil)

        // Touch ID zählt nur, wenn sie für die Einstellungen erlaubt ist.
        await model.confirmReauthorizationWithTouchID(reason: "confirm")
        #expect(model.destroyThreshold == nil && biometry.reasons.value.isEmpty)

        await model.confirmReauthorization(password: TestWorld.appPassword)
        #expect(model.pendingReauthorization == nil && model.destroyThreshold == 20)
        #expect(await world.service.settings().lockoutPolicy.destroyAfterTotalFailures == 20)

        // Eingeschaltet: die Zahl ändert sich direkt, die Stufen bleiben unberührt davon.
        await model.setDestroy(enabled: true, threshold: 10)
        #expect(model.destroyThreshold == 10 && model.pendingReauthorization == nil)
        await model.select(.escalating)
        #expect(model.destroyThreshold == 10)
        await model.setDestroy(enabled: false, threshold: 10)
        #expect(model.destroyThreshold == nil)

        await model.setTouchIDForSettings(true)
        await model.setDestroy(enabled: true, threshold: 7)
        biometry.succeeds.value = false
        await model.confirmReauthorizationWithTouchID(reason: "confirm")
        #expect(model.gateFeedback == .touchIDFailed && model.destroyThreshold == nil)
        biometry.succeeds.value = true
        await model.confirmReauthorizationWithTouchID(reason: "confirm")
        #expect(model.destroyThreshold == 7 && biometry.reasons.value == ["confirm", "confirm"])
    }

    @Test func togglesAreSavedAtOnce() async throws {
        let world = try TestWorld()
        let model = try await opened(world)
        await model.setIdleLock(enabled: false)
        await model.setIdleLock(minutes: 0)
        await model.setRequireAppPassword(false)
        await model.setTouchIDForSettings(true)
        await model.setCheckForUpdatesAutomatically(false)

        let saved = try world.store.load().settings
        #expect(!saved.idleLockEnabled && saved.idleLockMinutes == 1)
        #expect(!saved.requireAppPassword && saved.touchIDForSettings && !saved.checkForUpdatesAutomatically)
        #expect(model.settings == saved)

        world.store.failsOnSave.value = true
        await model.setIdleLock(enabled: true)
        #expect(model.failure == .other("injected") && !model.settings.idleLockEnabled)
    }

    @Test func updateSearchFollowsTheSettingAndTheGate() async throws {
        let world = try TestWorld()
        let updater = FakeUpdater()
        updater.lastCheck = TestWorld.start
        let model = try await opened(world, updates: updater)
        #expect(model.updateStatus == UpdateStatus(isConfigured: true, canCheck: true, lastCheck: TestWorld.start))

        // Die Einstellung geht erst nach dem Speichern an den Updater.
        await model.setCheckForUpdatesAutomatically(false)
        await model.setCheckForUpdatesAutomatically(true)
        #expect(updater.automaticChecks == [false, true])
        world.store.failsOnSave.value = true
        await model.setCheckForUpdatesAutomatically(false)
        #expect(updater.automaticChecks == [false, true, true] && model.settings.checkForUpdatesAutomatically)
        world.store.failsOnSave.value = false

        // Während der Suche ist "Jetzt suchen" aus, ein zweiter Klick beginnt keine zweite.
        model.checkForUpdatesNow()
        #expect(updater.checks == 1 && !model.updateStatus.canCheck)
        model.checkForUpdatesNow()
        #expect(updater.checks == 1)
        let finished = TestWorld.start.addingTimeInterval(90)
        updater.finishCheck(at: finished)
        #expect(model.updateStatus == UpdateStatus(isConfigured: true, canCheck: true, lastCheck: finished))

        // Hinter der Sperre sucht nichts.
        model.lock()
        model.checkForUpdatesNow()
        #expect(updater.checks == 1)
    }

    /// Ein Build ohne Feed und Schlüssel, etwa der Prüf-Build: nichts zu suchen.
    @Test func buildWithoutUpdateFeedOffersNoSearch() async throws {
        let updater = FakeUpdater()
        updater.isConfigured = false
        updater.canCheckForUpdates = false
        let model = try await opened(try TestWorld(), updates: updater)
        #expect(model.updateStatus == UpdateStatus())
        model.checkForUpdatesNow()
        #expect(updater.checks == 0)
    }

    @Test func changesTheAppPassword() async throws {
        let world = try TestWorld()
        let model = try await opened(world)
        var mismatched = Self.newPassword
        mismatched.confirmation = "something else 1"
        #expect(await !model.changeAppPassword(current: TestWorld.appPassword, new: mismatched))
        #expect(await !model.changeAppPassword(current: "wrong password 1", new: Self.newPassword))
        #expect(model.gateFeedback == .wrongPassword(remainingAttempts: 4))

        #expect(await model.changeAppPassword(current: TestWorld.appPassword, new: Self.newPassword))
        #expect(model.gateFeedback == .none)
        #expect(try await world.service.verifyAppPassword("a new password 1") == .granted)

        world.store.failsOnSave.value = true
        #expect(await !model.changeAppPassword(current: "a new password 1", new: Self.newPassword))
        #expect(model.failure == .other("injected"))
    }

    @Test func gateReportsAFailingStore() async throws {
        let world = try TestWorld()
        try await world.setUp()
        _ = try await world.service.verifyAppPassword("wrong password 1")
        let model = SettingsModel(service: world.service, biometry: FakeBiometry(), updates: FakeUpdater())
        await model.load()
        world.store.failsOnSave.value = true
        model.gatePassword = TestWorld.appPassword
        await model.unlock()
        #expect(model.gate == .locked && model.failure == .other("injected"))
    }
}

@MainActor
@Suite struct FirstRunModelTests {
    @Test func setsThePasswordRegistersTheLoginItemAndWaitsForTheExtension() async throws {
        let world = try TestWorld()
        try await world.service.start()
        let system = FakeSystem()
        let model = FirstRunModel(service: world.service, system: system)
        #expect(model.step == .password && !model.canSavePassword && model.loginItem == .pending)
        await model.savePassword()
        model.finish()
        #expect(model.step == .password)

        model.input.password = TestWorld.appPassword
        model.input.confirmation = TestWorld.appPassword
        #expect(model.canSavePassword)
        await model.savePassword()
        #expect(model.step == .finderExtension && model.failure == nil && !model.isBusy)
        #expect(model.input == NewPasswordInput())
        #expect(model.loginItem == .registered && system.loginItemRegistrations == 1)
        #expect(await !world.service.needsFirstRun)

        #expect(!model.isExtensionEnabled)
        model.openExtensionSettings()
        #expect(system.settingsShown == 1)
        system.isFinderExtensionEnabled = true
        model.refreshExtensionState()
        #expect(model.isExtensionEnabled)
        model.finish()
        #expect(model.step == .finished)
    }

    @Test func reportsAFailedLoginItemAndAFailedSave() async throws {
        let world = try TestWorld()
        try await world.service.start()
        let system = FakeSystem()
        system.loginItemError = TestFailure.injected
        let model = FirstRunModel(service: world.service, system: system)
        model.input.password = TestWorld.appPassword
        model.input.confirmation = TestWorld.appPassword

        world.store.failsOnSave.value = true
        await model.savePassword()
        #expect(model.step == .password && model.failure == .other("injected"))

        world.store.failsOnSave.value = false
        await model.savePassword()
        #expect(model.step == .finderExtension && model.failure == nil)
        #expect(model.loginItem == .failed)
    }
}
