import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine
import LatchFoldTestSupport
import Testing
@testable import LatchFoldAppKit

@Suite struct FolderServiceStartTests {
    @Test func firstStartHasNothingAndSavesNothing() async throws {
        let world = try TestWorld()
        #expect(try await world.service.start().isEmpty)
        #expect(await world.service.folders().isEmpty)
        #expect(await world.service.needsFirstRun)
        #expect(world.store.saveCount.value == 0)
        #expect(world.lastBroadcast == [])
    }

    @Test func passesOnWhatTheEngineRecovered() async throws {
        let world = try TestWorld()
        let report = RecoveryReport(journal: world.root.appendingPathComponent("x.json"), outcome: .rolledBack)
        world.vault.recoveryReports.value = [report]
        #expect(try await world.service.start() == [report])
    }

    @Test func unreadableConfigurationStopsTheStart() async throws {
        let world = try TestWorld()
        let broken = FolderService(environment: {
            var environment = world.service.environment
            environment.store = ConfigurationStore(keys: InMemoryStore(), blobs: InMemoryStore(Data([1, 2, 3])))
            return environment
        }())
        await #expect(throws: ConfigurationError.keyMissing) { try await broken.start() }
    }

    /// Ein zweiter Dienst auf derselben Ablage steht für den nächsten Start der App.
    private func restarted(_ world: TestWorld) async throws -> FolderService {
        let next = FolderService(environment: world.service.environment)
        try await next.start()
        return next
    }

    @Test func registryAndCountersSurviveARestart() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        _ = try await world.service.authenticate(folder: folder.id, with: .password("wrong password 1"))

        let next = try await restarted(world)
        let listed = await next.folders()
        #expect(listed.map(\.id) == [folder.id])
        #expect(listed[0].failedAttempts == 1)
        #expect(listed[0].state == .locked)
        #expect(await !next.needsFirstRun)
    }

    /// Nach einem Neustart des Macs steht im Register noch "entsperrt", eingehängt ist nichts.
    @Test func staleUnlockedStateIsTidiedUp() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        world.vault.mounted.value = []
        let relocksBefore = world.vault.relockCount.value

        let next = try await restarted(world)
        #expect(world.vault.relockCount.value == relocksBefore + 1)
        #expect(await next.folders().first?.state == .locked)
        #expect(await next.configuration.registry.folder(withID: folder.id)?.state == .locked)
        #expect(world.lastBroadcast == [])
    }

    /// Wurde nur die App neu gestartet, hängt der Ordner noch. Die Überwachung läuft weiter,
    /// ohne Annahme, dass Finder ihn zeigt.
    @Test func stillMountedFolderIsTrackedAgain() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()

        let next = try await restarted(world)
        #expect(await next.folders().first?.state == .unlocked)
        #expect(world.lastBroadcast == [folder.path])
        #expect(await next.autoLockStates[folder.id]?.isVisibleInFinder == false)
        #expect(await next.dueChecks[folder.id] == TestWorld.start.addingTimeInterval(300))
    }

    @Test func missingPackageIsOfflineAndComesBack() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let package = world.package()
        let parked = world.root.appendingPathComponent("parked.latchfold")
        try FileManager.default.moveItem(at: package.url, to: parked)
        // Die Bookmark zeigt auf etwas, das kein Paket am erwarteten Ort ist: der Pfad bleibt.
        try await world.service.updateFolder(folder.id) { $0.bookmark = Data([1, 2, 3]) }

        #expect(await world.service.folders().first?.state == .offline)
        #expect(await world.service.configuration.registry.folder(withID: folder.id)?.state == .offline)

        try FileManager.default.moveItem(at: parked, to: package.url)
        #expect(await world.service.folders().first?.state == .locked)
    }

    /// Im gesperrten Zustand umbenannt oder verschoben: die Bookmark findet das Paket wieder.
    @Test func movedPackageIsFollowedByItsBookmark() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let elsewhere = world.root.appendingPathComponent("Archiv", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let moved = elsewhere.appendingPathComponent("Steuern.latchfold")
        try FileManager.default.moveItem(at: world.package().url, to: moved)

        let listed = await world.service.folders()
        #expect(listed.map(\.id) == [folder.id])
        #expect(listed[0].name == "Steuern")
        #expect(listed[0].state == .locked)
        #expect(listed[0].path.hasSuffix("/Archiv/Steuern"))
    }

    /// Von aussen ausgehängt: die Überwachung endet beim nächsten Abgleich.
    @Test func externallyDetachedFolderStopsBeingTracked() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        world.vault.mounted.value = []

        #expect(await world.service.folders().first?.state == .locked)
        #expect(await world.service.autoLockStates[folder.id] == nil)
        #expect(world.lastBroadcast == [])
    }
}

@Suite struct FolderServiceLockTests {
    /// Auch wer den Assistenten umgeht, sperrt in einem Cloud-Ordner nichts: es entsteht kein
    /// Paket, kein Eintrag im Register, und der Ordner bleibt, wie er ist.
    @Test(arguments: [
        ("Dropbox/Tax", SyncService.dropbox),
        ("Library/Mobile Documents/com~apple~CloudDocs/Tax", .iCloudDrive),
        ("Library/CloudStorage/OneDrive-Personal/Tax", .oneDrive),
        ("Library/CloudStorage/Box-Box/Tax", .other),
    ])
    func lockingInsideASyncedFolderIsRefused(relativePath: String, expected: SyncService) async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try world.makeFolder(relativePath)
        let vault = try await world.service.makeVault(
            password: TestWorld.password, confirmation: TestWorld.password, folderName: "Tax", allowTouchID: false
        )
        await #expect(throws: FolderServiceError.syncedLocation(expected)) {
            try await world.service.lock(folder: folder, vault: vault)
        }
        #expect(FailureReason(FolderServiceError.syncedLocation(expected)) == .syncedLocation(expected))
        #expect(await world.service.folders().isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(!FileManager.default.fileExists(atPath: world.package(relativePath).url.path))
    }

    @Test func adviceNamesSyncFoldersAndConsentFolders() async throws {
        let world = try TestWorld()
        let plain = await world.service.advice(forLocking: world.home.appendingPathComponent("Projects/Tax"))
        #expect(plain == LockAdvice(syncService: nil, needsFolderAccessPrompt: false, touchIDAvailable: true))
        #expect(!plain.hasNotice)

        let documents = await world.service.advice(forLocking: world.home.appendingPathComponent("Documents/Tax"))
        #expect(documents.needsFolderAccessPrompt && documents.hasNotice)
        #expect(await world.service.advice(forLocking: world.home.appendingPathComponent("Desktop/Tax")).hasNotice)
        #expect(await !world.service.advice(forLocking: world.home.appendingPathComponent("Documents")).hasNotice)
        #expect(await !world.service.advice(forLocking: world.home.appendingPathComponent("Documents 2/Tax")).hasNotice)

        // Ein Cloud-Ordner ist kein Hinweis mehr: der Assistent lehnt ihn ab.
        let dropbox = await world.service.advice(forLocking: try world.makeFolder("Dropbox/Tax"))
        #expect(dropbox.syncService == .dropbox && !dropbox.hasNotice)
        let synced = LockAdvice(syncService: .other, needsFolderAccessPrompt: true, touchIDAvailable: false)
        #expect(synced.hasNotice)

        world.touchID.value = nil
        #expect(await !world.service.advice(forLocking: world.home).touchIDAvailable)
    }

    @Test func makeVaultChecksThePassword() async throws {
        let world = try TestWorld()
        await #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) {
            try await world.service.makeVault(password: "short", confirmation: "short", folderName: "X", allowTouchID: false)
        }
        await #expect(throws: PasswordPolicyError.mismatch) {
            try await world.service.makeVault(
                password: TestWorld.password, confirmation: TestWorld.password + "x", folderName: "X", allowTouchID: false
            )
        }
    }

    @Test func makeVaultIssuesEightCodesAndTheTouchIDSlotOnRequest() async throws {
        let world = try TestWorld()
        let with = try await world.service.makeVault(
            password: TestWorld.password, confirmation: TestWorld.password, folderName: "Tax 2026", allowTouchID: true
        )
        #expect(with.recoveryCodes.count == 8)
        #expect(Set(with.recoveryCodes).count == 8)
        #expect(with.touchIDEnabled && with.header.touchID != nil)
        #expect(world.touchIDNames.value == ["Tax 2026"])

        let without = try await world.service.makeVault(
            password: TestWorld.password, confirmation: TestWorld.password, folderName: "Tax 2026", allowTouchID: false
        )
        #expect(!without.touchIDEnabled && without.header.touchID == nil)
    }

    /// Ohne Secure Enclave oder mit scheiterndem Schlüssel entsteht der Ordner ohne Touch ID.
    @Test func makeVaultWorksWithoutTouchID() async throws {
        let world = try TestWorld()
        world.touchID.value = nil
        let unavailable = try await world.service.makeVault(
            password: TestWorld.password, confirmation: TestWorld.password, folderName: "X", allowTouchID: true
        )
        #expect(!unavailable.touchIDEnabled)

        world.touchID.value = CancellingKeyProvider()
        let failing = try await world.service.makeVault(
            password: TestWorld.password, confirmation: TestWorld.password, folderName: "X", allowTouchID: true
        )
        #expect(!failing.touchIDEnabled && failing.header.touchID == nil)
    }

    @Test func lockRegistersTheFolderWithBookmark() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let steps = Shared<[VaultStep]>([])
        let folder = try world.makeFolder()
        let vault = try await world.service.makeVault(
            password: TestWorld.password, confirmation: TestWorld.password, folderName: "Tax 2026", allowTouchID: true
        )
        let summary = try await world.service.lock(folder: folder, vault: vault) { step in
            steps.update { $0.append(step) }
        }

        #expect(steps.value == VaultStep.lockSequence)
        #expect(summary.name == "Tax 2026")
        #expect(summary.path == folder.path)
        #expect(summary.location == world.home.path)
        #expect(summary.state == .locked)
        #expect(summary.touchIDEnabled)
        #expect(summary.sizeBytes == nil)
        #expect(summary.revealURL == world.package().url)
        #expect(!world.exists(folder))
        #expect(world.exists(world.package().url))

        let registered = try #require(await world.service.configuration.registry.folder(withID: summary.id))
        #expect(registered.bookmark != nil)
        #expect(world.lastBroadcast == [])
        #expect(await world.service.offersTouchID(for: summary.id))
    }

    @Test func foldersAreSortedAndCarryTheirSize() async throws {
        let world = try TestWorld()
        try await world.setUp()
        try await world.lockFolder("Zebra")
        try await world.lockFolder("alpha 10")
        try await world.lockFolder("alpha 9")
        let listed = await world.service.folders()
        #expect(listed.map(\.name) == ["alpha 9", "alpha 10", "Zebra"])
        #expect(listed.allSatisfy { ($0.sizeBytes ?? 0) > 0 })
    }

    @Test func failedLockRegistersNothing() async throws {
        let world = try TestWorld()
        try await world.setUp()
        world.vault.lockError.value = VaultError.reservedName(".Trashes")
        await #expect(throws: VaultError.reservedName(".Trashes")) { try await world.lockFolder() }
        #expect(await world.service.folders().isEmpty)
    }

    /// Bleibt vom Original etwas liegen, ist der Ordner trotzdem gesperrt: er steht im Register
    /// und lässt sich entsperren. Der Fehler nennt Ordner und Rest.
    @Test func lockThatLeavesPartOfTheOriginalStillRegistersTheFolder() async throws {
        let world = try TestWorld()
        try await world.setUp()
        world.vault.leavesRemainder.value = true
        let folder = try world.makeFolder()
        let remainder = folder.deletingLastPathComponent().appendingPathComponent(".Tax 2026.latchfold-original")
        let failure = VaultError.originalRemains(folder: folder.path, remainder: remainder.path)
        await #expect(throws: failure) { try await world.lockFolder() }
        #expect(FailureReason(failure) == .originalRemains(folderName: "Tax 2026", remainder: remainder.path))

        let listed = await world.service.folders()
        #expect(listed.map(\.name) == ["Tax 2026"] && listed.first?.state == .locked)
        #expect(world.exists(world.package().url) && world.exists(remainder))
    }

    /// Ein Eintrag, dessen Paket verschwunden war, wird beim erneuten Sperren am selben Ort ersetzt.
    @Test func lockingAtAKnownPathRefreshesTheEntry() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let first = try await world.lockFolder(allowTouchID: true).summary
        try FileManager.default.removeItem(at: world.package().url)
        let second = try await world.lockFolder(allowTouchID: false).summary
        #expect(second.id == first.id)
        #expect(!second.touchIDEnabled)
        #expect(await world.service.folders().count == 1)
    }

    @Test func adoptTakesInAForeignPackageOnce() async throws {
        let world = try TestWorld()
        try await world.setUp()
        try await world.lockFolder()
        // Ein zweiter Dienst mit leerem Register sieht dasselbe Paket als fremd.
        let other = try TestWorld()
        try await other.setUp()
        let adopted = try await other.service.adopt(world.package())
        #expect(adopted.displayName == "Tax 2026" && adopted.touchIDEnabled)
        #expect(try await other.service.adopt(world.package()) == adopted)

        let empty = world.home.appendingPathComponent("Leer.latchfold", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        await #expect(throws: VaultError.self) { try await other.service.adopt(VaultPackage(url: empty)) }
    }
}

@Suite struct FolderServiceAuthenticationTests {
    @Test func unknownAndOfflineFoldersAreErrors() async throws {
        let world = try TestWorld()
        try await world.setUp()
        await #expect(throws: FolderServiceError.unknownFolder) {
            try await world.service.authenticate(folder: UUID(), with: .touchID)
        }
        let folder = try await world.lockFolder().summary
        try FileManager.default.removeItem(at: world.package().url)
        await #expect(throws: FolderServiceError.folderOffline) {
            try await world.service.authenticate(folder: folder.id, with: .password(TestWorld.password))
        }
        #expect(await !world.service.offersTouchID(for: folder.id))
        #expect(await !world.service.offersTouchID(for: UUID()))
    }

    @Test func rightPasswordGrantsWithoutTouchingTheCounters() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let saves = world.store.saveCount.value
        let result = try await world.service.authenticate(folder: folder.id, with: .password(TestWorld.password))
        guard case .granted(let grant, let left) = result else {
            Issue.record("expected a grant, got \(result)")
            return
        }
        #expect(grant.folderID == folder.id)
        #expect(left == nil)
        #expect(world.store.saveCount.value == saves)
    }

    /// Standardregel: fünf Versuche, dann eine Stunde. Jeder Fehlversuch ist gespeichert.
    @Test func wrongPasswordsCountDownAndBlock() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        for remaining in [4, 3, 2, 1] {
            #expect(try await world.service.authenticate(folder: folder.id, with: .password("wrong password 1"))
                == .wrongSecret(remainingAttempts: remaining))
        }
        let until = TestWorld.start.addingTimeInterval(3600)
        #expect(try await world.service.authenticate(folder: folder.id, with: .password("wrong password 1"))
            == .blocked(until: until, failures: 5))

        // Während der Sperre wird auch das richtige Passwort nicht geprüft, und Touch ID ebenso wenig.
        #expect(try await world.service.authenticate(folder: folder.id, with: .password(TestWorld.password))
            == .blocked(until: until, failures: 5))
        #expect(try await world.service.authenticate(folder: folder.id, with: .touchID)
            == .blocked(until: until, failures: 5))
        let summary = try #require(await world.service.folders().first)
        #expect(summary.state == .blocked && summary.blockedUntil == until && summary.failedAttempts == 5)

        world.advance(by: 3600)
        #expect(await world.service.folders().first?.state == .locked)
        _ = try await world.grant(for: folder.id)
        #expect(await world.service.folders().first?.failedAttempts == 0)
    }

    @Test func recoveryCodeWorksExactlyOnce() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let (folder, codes) = try await world.lockFolder()
        let typed = codes[2].lowercased().replacingOccurrences(of: "-", with: " ")

        let result = try await world.service.authenticate(folder: folder.id, with: .recoveryCode(typed))
        guard case .granted(_, let left) = result else {
            Issue.record("expected a grant, got \(result)")
            return
        }
        #expect(left == 7)
        #expect(try world.package().readHeader().remainingRecoveryCodes == 7)
        #expect(try await world.service.authenticate(folder: folder.id, with: .recoveryCode(codes[2]))
            == .wrongSecret(remainingAttempts: 4))
        #expect(try world.package().readHeader().remainingRecoveryCodes == 7)
    }

    @Test func malformedRecoveryCodeIsNotCounted() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        for input in ["", "ABCD-EFGH", "0000-0000-0000"] {
            #expect(try await world.service.authenticate(folder: folder.id, with: .recoveryCode(input))
                == .invalidRecoveryCode)
        }
        #expect(await world.service.folders().first?.failedAttempts == 0)
    }

    @Test func touchIDGrantsAndItsFailuresAreNotCounted() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        world.touchIDNames.value = []
        guard case .granted = try await world.service.authenticate(folder: folder.id, with: .touchID) else {
            Issue.record("expected a grant")
            return
        }
        #expect(world.touchIDNames.value == ["Tax 2026"])

        // Abgebrochener Dialog, dann ein Mac ohne nutzbare Touch ID.
        world.touchID.value = CancellingKeyProvider()
        #expect(try await world.service.authenticate(folder: folder.id, with: .touchID) == .touchIDFailed)
        world.touchID.value = nil
        #expect(try await world.service.authenticate(folder: folder.id, with: .touchID) == .touchIDFailed)
        #expect(await !world.service.offersTouchID(for: folder.id))
        #expect(await world.service.folders().first?.failedAttempts == 0)
    }

    @Test func folderWithoutTouchIDSlotDoesNotOfferIt() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder(allowTouchID: false).summary
        #expect(await !world.service.offersTouchID(for: folder.id))
        #expect(try await world.service.authenticate(folder: folder.id, with: .touchID) == .touchIDFailed)
    }

    /// Ein beschädigter Header ist kein falsches Passwort: der Fehler geht durch, gezählt wird nichts.
    @Test func damagedHeaderIsAnErrorNotAFailedAttempt() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        try Data("{".utf8).write(to: world.package().url.appendingPathComponent("header.json"))
        await #expect(throws: VaultHeaderError.malformed) {
            try await world.service.authenticate(folder: folder.id, with: .password(TestWorld.password))
        }
        #expect(await world.service.folders().first?.failedAttempts == 0)
    }

    @Test func destroyAfterTheConfiguredNumberOfFailures() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        try await world.service.updateSettings { $0.lockoutPolicy = try! LockoutPolicy.standard.withDestroyThreshold(3) }

        #expect(try await world.service.authenticate(folder: folder.id, with: .password("wrong password 1"))
            == .wrongSecret(remainingAttempts: 4))
        #expect(try await world.service.authenticate(folder: folder.id, with: .recoveryCode("2222-2222-2222"))
            == .wrongSecret(remainingAttempts: 3))
        #expect(try await world.service.authenticate(folder: folder.id, with: .password("wrong password 3")) == .destroyed)

        #expect(!world.exists(world.package().url))
        #expect(!world.exists(URL(fileURLWithPath: folder.path)))
        #expect(await world.service.folders().isEmpty)
        #expect(await world.service.autoLockStates.isEmpty)
        #expect(world.lastBroadcast == [])
    }

    /// Wird die Schwelle nachträglich unter den Zählerstand gesenkt, greift sie beim nächsten
    /// Versuch, noch bevor ein Passwort geprüft wird.
    @Test func loweredThresholdDestroysBeforeChecking() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        for _ in 0 ..< 2 {
            _ = try await world.service.authenticate(folder: folder.id, with: .password("wrong password 1"))
        }
        try await world.service.updateSettings { $0.lockoutPolicy = try! LockoutPolicy.standard.withDestroyThreshold(2) }
        #expect(try await world.service.authenticate(folder: folder.id, with: .password(TestWorld.password)) == .destroyed)
        #expect(!world.exists(world.package().url))
    }

    @Test func failedSaveOfAFailedAttemptIsAnError() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        world.store.failsOnSave.value = true
        await #expect(throws: TestFailure.injected) {
            try await world.service.authenticate(folder: folder.id, with: .password("wrong password 1"))
        }
    }
}
