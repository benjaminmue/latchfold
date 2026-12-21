import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine
import LatchFoldTestSupport
import Testing
@testable import LatchFoldAppKit

@MainActor
@Suite struct LockWizardModelTests {
    private func model(
        _ world: TestWorld, folder: URL, advice: LockAdvice? = nil
    ) async -> LockWizardModel {
        let advice = if let advice { advice } else { await world.service.advice(forLocking: folder) }
        return LockWizardModel(folder: folder, advice: advice, service: world.service)
    }

    @Test func walksThroughTheThreeStepsAndLocks() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try world.makeFolder()
        let wizard = await model(world, folder: folder)
        #expect(wizard.folderName == "Tax 2026")
        #expect(wizard.step == .password && wizard.numberedStep == 1)
        #expect(!wizard.canContinue && !wizard.canGoBack)

        // Schritt 1: zu kurz, ungleich, dann gültig.
        await wizard.advance()
        #expect(wizard.step == .password)
        wizard.input.password = TestWorld.password
        wizard.input.confirmation = "something else"
        #expect(!wizard.canContinue)
        wizard.input.confirmation = TestWorld.password
        #expect(wizard.canContinue)
        await wizard.advance()

        // Schritt 2: ohne das Häkchen geht es nicht weiter. Touch ID ist vorgewählt.
        #expect(wizard.step == .acknowledgement && wizard.numberedStep == 2)
        #expect(wizard.allowTouchID && !wizard.canContinue && wizard.canGoBack)
        wizard.goBack()
        #expect(wizard.step == .password)
        await wizard.advance()
        wizard.savedInPasswordManager = true
        await wizard.advance()

        // Schritt 3: acht Codes, das Passwort steht nicht mehr im Modell.
        #expect(wizard.step == .recoveryCodes && wizard.numberedStep == 3)
        #expect(wizard.recoveryCodes.count == 8)
        #expect(wizard.input == NewPasswordInput())
        #expect(!wizard.canContinue && !wizard.canGoBack)
        wizard.goBack()
        #expect(wizard.step == .recoveryCodes)
        wizard.storedRecoveryCodes = true
        await wizard.advance()

        #expect(wizard.step == .done && wizard.numberedStep == nil)
        #expect(wizard.progress == 1)
        #expect(wizard.recoveryCodes.isEmpty)
        #expect(!wizard.canContinue && !wizard.isBusy)
        let locked = try #require(await world.service.folders().first)
        #expect(locked.state == .locked && locked.touchIDEnabled)
        _ = try await world.grant(for: locked.id)
    }

    @Test func showsTheNoticeFirstWhenThereIsOne() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try world.makeFolder("Documents/Tax")
        let wizard = await model(world, folder: folder)
        #expect(wizard.advice.needsFolderAccessPrompt)
        #expect(wizard.step == .notice && wizard.numberedStep == nil && wizard.canContinue && !wizard.canGoBack)
        await wizard.advance()
        #expect(wizard.step == .password && wizard.canGoBack)
        wizard.goBack()
        #expect(wizard.step == .notice)
    }

    /// Ein Ordner in einem Cloud-Ordner: der Assistent beginnt mit der Ablehnung, fragt nach
    /// nichts und legt nichts an. Der Weg dorthin ist derselbe wie aus dem Finder: die URL.
    @Test func refusesAFolderInsideASyncedFolderBeforeAskingForAnything() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try world.makeFolder("Dropbox/Tax")
        let link = try #require(BridgeRequest(action: .lock, path: folder.path).url)
        #expect(await world.service.route(.url(link)) == .lockWizard(folder: folder))

        let wizard = await model(world, folder: folder)
        #expect(wizard.step == .failed(.syncedLocation(.dropbox)))
        #expect(wizard.numberedStep == nil && !wizard.canContinue && !wizard.canGoBack)
        wizard.input.password = TestWorld.password
        wizard.input.confirmation = TestWorld.password
        await wizard.advance()
        wizard.goBack()
        #expect(wizard.step == .failed(.syncedLocation(.dropbox)))
        #expect(wizard.recoveryCodes.isEmpty)
        #expect(await world.service.folders().isEmpty)
        #expect(world.exists(folder) && !world.exists(world.package("Dropbox/Tax").url))

        // Auch mit der Ankündigung für Dokumente geht die Ablehnung vor.
        let documents = await model(
            world, folder: folder,
            advice: LockAdvice(syncService: .iCloudDrive, needsFolderAccessPrompt: true, touchIDAvailable: true)
        )
        #expect(documents.step == .failed(.syncedLocation(.iCloudDrive)))
    }

    /// Ohne nutzbare Touch ID entsteht kein Slot, auch wenn das Häkchen noch auf seiner Vorgabe steht.
    @Test func withoutTouchIDNoSlotIsCreated() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let wizard = await model(
            world, folder: try world.makeFolder(),
            advice: LockAdvice(syncService: nil, needsFolderAccessPrompt: false, touchIDAvailable: false)
        )
        wizard.input.password = TestWorld.password
        wizard.input.confirmation = TestWorld.password
        await wizard.advance()
        wizard.savedInPasswordManager = true
        await wizard.advance()
        wizard.storedRecoveryCodes = true
        await wizard.advance()
        #expect(wizard.step == .done)
        #expect(await world.service.folders().first?.touchIDEnabled == false)
    }

    @Test func reportsWhyLockingFailed() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let wizard = await model(world, folder: try world.makeFolder())
        wizard.input.password = TestWorld.password
        wizard.input.confirmation = TestWorld.password
        await wizard.advance()
        wizard.savedInPasswordManager = true
        await wizard.advance()
        wizard.storedRecoveryCodes = true
        world.vault.lockError.value = VaultError.insufficientSpace(requiredBytes: 2, availableBytes: 1)
        await wizard.advance()
        #expect(wizard.step == .failed(.insufficientSpace(requiredBytes: 2, availableBytes: 1)))
        #expect(wizard.recoveryCodes.isEmpty && !wizard.canContinue)
        // Der Ordner ist unverändert, im Register steht nichts.
        #expect(world.exists(wizard.folder.appendingPathComponent("a.txt")))
        #expect(await world.service.folders().isEmpty)
    }
}

@MainActor
@Suite struct FolderPanelModelTests {
    private func panel(
        _ purpose: FolderPurpose, _ world: TestWorld, folder: FolderSummary
    ) async -> FolderPanelModel {
        let current = await world.service.folders().first { $0.id == folder.id } ?? folder
        return FolderPanelModel(
            purpose: purpose, folder: current,
            offersTouchID: await world.service.offersTouchID(for: folder.id), service: world.service
        )
    }

    @Test func unlocksWithThePasswordAndClosesAtOnce() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let panel = await panel(.open, world, folder: folder)
        #expect(panel.phase == .authentication && panel.feedback == .none)
        #expect(panel.offersTouchID && panel.canUseTouchID && !panel.canSubmit && !panel.isBlocked)

        await panel.submit()
        #expect(panel.phase == .authentication && panel.openedFolder == nil)

        panel.password = TestWorld.password
        #expect(panel.canSubmit)
        await panel.submit()
        #expect(panel.phase == .finished)
        #expect(panel.openedFolder?.path == folder.path)
        #expect(panel.password.isEmpty && panel.closesWhenFinished && !panel.isBusy)
    }

    /// Ein von aussen gelöschtes Volume: erst die Warnung, geöffnet wird nur auf Wunsch.
    @Test func replacedVolumeIsShownBeforeAnythingOpens() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        world.vault.replacedVolumes.value = [folder.path]
        let panel = await panel(.open, world, folder: folder)
        await panel.openReplacedVolume()
        #expect(panel.phase == .authentication)

        panel.password = TestWorld.password
        await panel.submit()
        #expect(panel.phase == .replacedVolume && panel.openedFolder == nil && !panel.isBusy)
        #expect(await world.service.folders().first?.state == .locked)

        await panel.openReplacedVolume()
        #expect(panel.phase == .finished && panel.openedFolder?.path == folder.path)
        #expect(await world.service.folders().first?.state == .unlocked)
        // Der Beleg ist verbraucht: ein zweiter Aufruf tut nichts mehr.
        await panel.openReplacedVolume()
        #expect(panel.phase == .finished)
    }

    @Test func wrongPasswordsShowTheRemainingAttemptsThenTheBlock() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let panel = await panel(.open, world, folder: folder)
        for remaining in [4, 3, 2, 1] {
            panel.password = "wrong password 1"
            await panel.submit()
            #expect(panel.feedback == .wrongPassword(remainingAttempts: remaining))
        }
        panel.password = "wrong password 1"
        await panel.submit()
        let until = TestWorld.start.addingTimeInterval(3600)
        #expect(panel.feedback == .blocked(until: until, failures: 5))
        #expect(panel.isBlocked && !panel.canSubmit && !panel.canUseTouchID)
        #expect(panel.phase == .authentication && panel.openedFolder == nil)

        // Ein neu geöffnetes Panel zeigt die Sperre sofort.
        let reopened = await self.panel(.open, world, folder: folder)
        #expect(reopened.feedback == .blocked(until: until, failures: 5))
        await reopened.useTouchID()
        #expect(reopened.openedFolder == nil)
    }

    @Test func recoveryCodeUnlocksAndStaysToShowWhatIsLeft() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let (folder, codes) = try await world.lockFolder()
        let panel = await panel(.open, world, folder: folder)
        panel.usesRecoveryCode = true
        #expect(!panel.canSubmit)

        panel.recoveryCode = "not a code"
        await panel.submit()
        #expect(panel.feedback == .invalidRecoveryCode)
        panel.recoveryCode = "2222-2222-2222"
        await panel.submit()
        #expect(panel.feedback == .wrongRecoveryCode(remainingAttempts: 4))

        panel.recoveryCode = codes[0]
        await panel.submit()
        #expect(panel.phase == .finished && panel.feedback == .none)
        #expect(panel.recoveryCodesLeft == 7 && !panel.closesWhenFinished)
        #expect(panel.recoveryCode.isEmpty && panel.openedFolder != nil)
    }

    @Test func touchIDUnlocksAndAFailedTouchLeavesThePassword() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let failing = await panel(.open, world, folder: folder)
        world.touchID.value = CancellingKeyProvider()
        await failing.useTouchID()
        #expect(failing.feedback == .touchIDFailed && failing.phase == .authentication && !failing.isBlocked)

        world.touchID.value = SoftwareKeyProvider()
        await failing.useTouchID()
        #expect(failing.phase == .finished && failing.closesWhenFinished)

        let without = await panel(.open, world, folder: try await world.lockFolder("Ohne", allowTouchID: false).summary)
        #expect(!without.offersTouchID && !without.canUseTouchID)
        await without.useTouchID()
        #expect(without.phase == .authentication && without.feedback == .none)
    }

    @Test func changePasswordAsksForTheNewOneAfterTheOld() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let panel = await panel(.changePassword, world, folder: folder)
        await panel.saveNewPassword()
        #expect(panel.phase == .authentication)

        panel.password = TestWorld.password
        await panel.submit()
        #expect(panel.phase == .newPassword && !panel.closesWhenFinished)

        panel.newPassword.password = "a new password 1"
        await panel.saveNewPassword()
        #expect(panel.phase == .newPassword)
        panel.newPassword.confirmation = "a new password 1"
        await panel.saveNewPassword()
        #expect(panel.phase == .finished && panel.newPassword == NewPasswordInput())
        _ = try await world.grant(for: folder.id, password: "a new password 1")

        // Der Beleg ist verbraucht: ein zweites Speichern ändert nichts mehr.
        panel.newPassword.password = "yet another one 1"
        panel.newPassword.confirmation = "yet another one 1"
        await panel.saveNewPassword()
        _ = try await world.grant(for: folder.id, password: "a new password 1")
    }

    @Test func newRecoveryCodesStayUntilConfirmed() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let (folder, oldCodes) = try await world.lockFolder()
        let panel = await panel(.newRecoveryCodes, world, folder: folder)
        panel.confirmRecoveryCodes()
        #expect(panel.phase == .authentication)

        panel.password = TestWorld.password
        await panel.submit()
        #expect(panel.phase == .recoveryCodes)
        #expect(panel.recoveryCodes.count == 8 && Set(panel.recoveryCodes).isDisjoint(with: oldCodes))
        panel.confirmRecoveryCodes()
        #expect(panel.phase == .recoveryCodes)
        panel.storedRecoveryCodes = true
        panel.confirmRecoveryCodes()
        #expect(panel.phase == .finished && panel.recoveryCodes.isEmpty)
    }

    @Test func removeProtectionRunsAfterThePassword() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let panel = await panel(.removeProtection, world, folder: folder)
        panel.password = "wrong password 1"
        await panel.submit()
        #expect(world.exists(world.package().url))

        panel.password = TestWorld.password
        await panel.submit()
        #expect(panel.phase == .finished)
        // Die Meldungen der einzelnen Schritte laufen auf dem Hauptthread nach.
        await Task.yield()
        #expect(panel.progress > 0)
        #expect(!world.exists(world.package().url))
        #expect(world.exists(URL(fileURLWithPath: folder.path).appendingPathComponent("a.txt")))
    }

    @Test func failuresAndDestructionEndThePanel() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        let busy = await panel(.removeProtection, world, folder: folder)
        world.vault.busyFolders.value = [folder.path]
        busy.password = TestWorld.password
        await busy.submit()
        #expect(busy.phase == .failed(.inUse) && !busy.isBusy)

        try await world.service.updateSettings { $0.lockoutPolicy = try! LockoutPolicy.standard.withDestroyThreshold(1) }
        let destroyed = await panel(.open, world, folder: folder)
        destroyed.password = "wrong password 1"
        await destroyed.submit()
        #expect(destroyed.phase == .destroyed)
        #expect(!world.exists(world.package().url))
    }
}
