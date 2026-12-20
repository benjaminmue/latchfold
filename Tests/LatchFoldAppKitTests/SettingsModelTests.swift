import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldAppKit

@MainActor
@Suite struct SettingsModelTests {
    private func opened(_ world: TestWorld, biometry: FakeBiometry = FakeBiometry()) async throws -> SettingsModel {
        try await world.setUp()
        let model = SettingsModel(service: world.service, biometry: biometry)
        await model.load()
        model.gatePassword = TestWorld.appPassword
        await model.unlock()
        return model
    }

    @Test func staysLockedUntilTheAppPasswordIsRight() async throws {
        let world = try TestWorld()
        try await world.setUp()
        try await world.lockFolder()
        let model = SettingsModel(service: world.service, biometry: FakeBiometry())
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
        let model = SettingsModel(service: world.service, biometry: FakeBiometry())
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
        let model = SettingsModel(service: world.service, biometry: biometry)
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
        let model = SettingsModel(service: world.service, biometry: FakeBiometry())
        await model.load()
        #expect(model.gate == .unlocked && model.folders.count == 1)
    }

    @Test func nothingChangesWhileTheGateIsLocked() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        try FileManager.default.removeItem(at: world.package().url)
        let model = SettingsModel(service: world.service, biometry: FakeBiometry())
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
        await model.setCheckForUpdatesDaily(false)

        let saved = try world.store.load().settings
        #expect(!saved.idleLockEnabled && saved.idleLockMinutes == 1)
        #expect(!saved.requireAppPassword && saved.touchIDForSettings && !saved.checkForUpdatesDaily)
        #expect(model.settings == saved)

        world.store.failsOnSave.value = true
        await model.setIdleLock(enabled: true)
        #expect(model.failure == .other("injected") && !model.settings.idleLockEnabled)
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
        let model = SettingsModel(service: world.service, biometry: FakeBiometry())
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
