import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine
import Testing
@testable import LatchFoldAppKit

@Suite struct FolderServiceActionTests {
    @Test func openMountsTracksAndAnnounces() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let grant = try await world.grant(for: folder.id)

        let opened = try await world.service.open(grant)
        #expect(opened.path == folder.path)
        #expect(world.exists(opened.appendingPathComponent("a.txt")))
        #expect(world.lastBroadcast == [folder.path])
        let summary = try #require(await world.service.folders().first)
        #expect(summary.state == .unlocked)
        #expect(summary.revealURL.path == folder.path)
        #expect(await world.service.configuration.registry.folder(withID: folder.id)?.state == .unlocked)
        #expect(await world.service.autoLockStates[folder.id]?.isVisibleInFinder == true)

        // Ein zweites Öffnen hängt nichts neu ein.
        #expect(try await world.service.open(grant).path == folder.path)
    }

    @Test func openNeedsTheRightKeyAndAnExistingFolder() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let first = try await world.lockFolder("Eins").summary
        let second = try await world.lockFolder("Zwei").summary
        let foreign = Grant(folderID: second.id, folderKey: try await world.grant(for: first.id).folderKey)
        await #expect(throws: VaultHeaderError.folderKeyMismatch) { try await world.service.open(foreign) }
        #expect(await world.service.folders().allSatisfy { $0.state == .locked })

        let grant = try await world.grant(for: first.id)
        try await world.service.unregister(first.id)
        await #expect(throws: FolderServiceError.unknownFolder) { try await world.service.open(grant) }
    }

    @Test func lockNowLocksOrReportsWhoIsInTheWay() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        await #expect(throws: FolderServiceError.notUnlocked) { try await world.service.lockNow(folder: folder.id) }
        await #expect(throws: FolderServiceError.unknownFolder) { try await world.service.lockNow(folder: UUID()) }

        _ = try await world.service.open(world.grant(for: folder.id))
        world.vault.busyFolders.value = [folder.path]
        world.openFiles.value = [folder.path: ["Preview", "TextEdit"]]
        #expect(try await world.service.lockNow(folder: folder.id) == .inUse(processNames: ["Preview", "TextEdit"]))
        #expect(await world.service.folders().first?.state == .unlocked)

        // Die Sperre steht an: sobald nichts mehr offen ist, gelingt sie ohne weiteres Zutun.
        world.vault.busyFolders.value = []
        world.openFiles.value = [:]
        world.advance(by: 30)
        await world.service.runDueChecks()
        #expect(await world.service.folders().first?.state == .locked)

        _ = try await world.service.open(world.grant(for: folder.id))
        #expect(try await world.service.lockNow(folder: folder.id) == .locked)
        #expect(world.lastBroadcast == [])
        #expect(await world.service.configuration.registry.folder(withID: folder.id)?.state == .locked)
    }

    /// Das Volume ist gelöst, das Gerät des Images hängt noch: der Ordner gilt weiter als
    /// entsperrt, "Jetzt sperren" hängt das Gerät ab, und Öffnen hängt neu ein.
    @Test func attachedImageWithoutVolumeIsStillUnlocked() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        try world.vault.unmountExternally(world.package(), keepingDevice: true)
        #expect(await world.service.folders().first?.state == .unlocked)
        #expect(world.lastBroadcast == [folder.path])

        // Das Gerät ist noch belegt: die Sperre steht an und wird wiederholt.
        world.vault.busyFolders.value = [folder.path]
        #expect(try await world.service.lockNow(folder: folder.id) == .inUse(processNames: []))
        #expect(await world.service.folders().first?.state == .unlocked)
        world.vault.busyFolders.value = []
        world.advance(by: 30)
        await world.service.runDueChecks()
        #expect(await world.service.folders().first?.state == .locked)
        #expect(world.vault.attachedOnly.value.isEmpty && world.lastBroadcast == [])

        // Öffnen aus derselben Lage hängt wirklich ein, statt den leeren Ort zurückzugeben.
        _ = try await world.service.open(world.grant(for: folder.id))
        try world.vault.unmountExternally(world.package(), keepingDevice: true)
        let reopened = try await world.service.open(world.grant(for: folder.id))
        #expect(world.exists(reopened.appendingPathComponent("a.txt")))
        #expect(world.vault.attachedOnly.value.isEmpty)
    }

    /// Finder zeigt Icon und Badge sonst erst nach erneutem Öffnen des Fensters richtig: jeder
    /// Wechsel weist ihn auf den umgebenden Ordner, den Ordner und das Paket hin.
    @Test func everyStateChangeIsAnnouncedToFinder() async throws {
        let world = try TestWorld()
        try await world.setUp()
        func modified(_ url: URL) throws -> Date? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        }
        let folder = try await world.lockFolder().summary
        let expected = [world.home.path, folder.path, world.package().url.path]
        #expect(world.finderRefreshes.value == [expected])
        #expect(try modified(world.home) == TestWorld.start)

        world.advance(by: 10)
        _ = try await world.service.open(world.grant(for: folder.id))
        #expect(world.finderRefreshes.value == [expected, expected])
        #expect(try modified(world.home) == TestWorld.start.addingTimeInterval(10))

        // Eine Meldung der Erweiterung ändert nichts an der Gestalt: kein Hinweis.
        await world.service.handle(.hello)
        #expect(world.finderRefreshes.value.count == 2)

        #expect(try await world.service.lockNow(folder: folder.id) == .locked)
        #expect(world.finderRefreshes.value.count == 3)

        try await world.service.removeProtection(world.grant(for: folder.id))
        #expect(world.finderRefreshes.value == Array(repeating: expected, count: 4))
        #expect(world.lastBroadcast == [])
    }

    /// "Auswerfen" im Finder hängt den Ordner an LatchFold vorbei aus. Danach ist alles wie
    /// nach "Jetzt sperren".
    @Test func externalEjectFinishesTheLock() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        let other = try await world.unlockedFolder("Other")
        await world.service.finishExternalUnmounts()
        #expect(world.vault.relockCount.value == 0)

        try world.vault.unmountExternally(world.package(), keepingDevice: true)
        await world.service.finishExternalUnmounts()
        #expect(world.vault.relockCount.value == 1 && world.vault.attachedOnly.value.isEmpty)
        #expect(world.lastBroadcast == [other.path])
        #expect(await world.service.autoLockStates[folder.id] == nil)
        #expect(await world.service.configuration.registry.folder(withID: folder.id)?.state == .locked)
        #expect(await world.service.configuration.registry.folder(withID: other.id)?.state == .unlocked)

        // Auch ohne Meldung des Systems: die regelmässige Prüfung bemerkt es.
        try world.vault.unmountExternally(world.package("Other"), keepingDevice: false)
        await world.service.runDueChecks()
        #expect(world.lastBroadcast == [])
        #expect(await world.service.configuration.registry.folder(withID: other.id)?.state == .locked)
    }

    /// Ein von aussen gelöschtes Volume öffnet erst nach bestätigter Warnung.
    @Test func replacedVolumeNeedsConfirmation() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        world.vault.replacedVolumes.value = [folder.path]
        let grant = try await world.grant(for: folder.id)
        await #expect(throws: VaultError.volumeReplaced) { try await world.service.open(grant) }
        #expect(await world.service.folders().first?.state == .locked)
        #expect(await world.service.autoLockStates[folder.id] == nil)

        #expect(try await world.service.open(grant, acceptingReplacedVolume: true).path == folder.path)
        #expect(await world.service.folders().first?.state == .unlocked)

        // Wird das Volume gelöscht, während der Ordner offen ist, sagt es "Jetzt sperren".
        world.vault.replacedVolumes.value = [folder.path]
        #expect(try await world.service.lockNow(folder: folder.id) == .lockedWithReplacedVolume)
        #expect(await world.service.folders().first?.state == .locked)
    }

    @Test func changePasswordReplacesTheOldOne() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let grant = try await world.grant(for: folder.id)
        await #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) {
            try await world.service.changePassword(grant, to: "short", confirmation: "short")
        }
        await #expect(throws: PasswordPolicyError.mismatch) {
            try await world.service.changePassword(grant, to: "a new password 1", confirmation: "a new password 2")
        }

        try await world.service.changePassword(grant, to: "a new password 1", confirmation: "a new password 1")
        #expect(try await world.service.authenticate(folder: folder.id, with: .password(TestWorld.password))
            == .wrongSecret(remainingAttempts: 4))
        _ = try await world.grant(for: folder.id, password: "a new password 1")
        #expect(try world.package().readHeader().remainingRecoveryCodes == 8)
    }

    @Test func newRecoveryCodesReplaceTheOldOnes() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let (folder, oldCodes) = try await world.lockFolder()
        let newCodes = try await world.service.regenerateRecoveryCodes(world.grant(for: folder.id))
        #expect(newCodes.count == 8 && Set(newCodes).isDisjoint(with: oldCodes))
        #expect(try await world.service.authenticate(folder: folder.id, with: .recoveryCode(oldCodes[0]))
            == .wrongSecret(remainingAttempts: 4))
        guard case .granted = try await world.service.authenticate(folder: folder.id, with: .recoveryCode(newCodes[0]))
        else {
            Issue.record("new code was not accepted")
            return
        }
    }

    @Test func removeProtectionRestoresThePlainFolder() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        let steps = Shared<[VaultStep]>([])
        let restored = try await world.service.removeProtection(world.grant(for: folder.id)) { step in
            steps.update { $0.append(step) }
        }
        #expect(restored.path == folder.path)
        #expect(steps.value == VaultStep.removeProtectionSequence)
        #expect(world.exists(restored.appendingPathComponent("a.txt")))
        #expect(!world.exists(world.package().url))
        #expect(await world.service.folders().isEmpty)
    }

    /// Ein entsperrter Ordner wird zuerst gesperrt. Solange das nicht geht, bleibt alles, wie es ist.
    @Test func removeProtectionOfAnUnlockedFolderLocksFirst() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        let grant = try await world.grant(for: folder.id)
        world.vault.busyFolders.value = [folder.path]
        await #expect(throws: DiskImageError.inUse) { try await world.service.removeProtection(grant) }
        #expect(await world.service.folders().first?.state == .unlocked)
        #expect(world.exists(world.package().url))

        world.vault.busyFolders.value = []
        try await world.service.removeProtection(grant)
        #expect(await world.service.folders().isEmpty)
        #expect(await world.service.autoLockStates.isEmpty)
        #expect(world.lastBroadcast == [])
        #expect(world.exists(URL(fileURLWithPath: folder.path).appendingPathComponent("a.txt")))
    }

    @Test func forgetOnlyDropsOfflineFolders() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        await #expect(throws: FolderServiceError.notOffline) { try await world.service.forget(folder: folder.id) }
        await #expect(throws: FolderServiceError.unknownFolder) { try await world.service.forget(folder: UUID()) }

        try FileManager.default.removeItem(at: world.package().url)
        try await world.service.forget(folder: folder.id)
        #expect(await world.service.folders().isEmpty)
    }
}

@Suite struct FolderServiceAutoLockTests {
    @Test(arguments: SystemEvent.allCases)
    func systemEventsLockEveryUnlockedFolder(event: SystemEvent) async throws {
        let world = try TestWorld()
        try await world.setUp()
        _ = try await world.unlockedFolder("Eins")
        _ = try await world.unlockedFolder("Zwei")
        try await world.lockFolder("Drei")

        await world.service.handle(event)
        #expect(await world.service.folders().allSatisfy { $0.state == .locked })
        #expect(world.vault.mounted.value.isEmpty)
        #expect(await world.service.autoLockStates.isEmpty)
        #expect(world.lastBroadcast == [])
    }

    /// Offene Dateien: nichts wird erzwungen, die Sperre wird alle 30 Sekunden erneut versucht.
    @Test func sleepWithOpenFilesKeepsTryingWithoutForce() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        world.vault.busyFolders.value = [folder.path]

        await world.service.handle(.willSleep)
        #expect(await world.service.folders().first?.state == .unlocked)
        #expect(await world.service.autoLockStates[folder.id]?.pendingLock == .systemSleep)
        #expect(await world.service.dueChecks[folder.id] == TestWorld.start.addingTimeInterval(30))

        // Vor dem Zeitpunkt geschieht nichts.
        let relocks = world.vault.relockCount.value
        world.advance(by: 29)
        await world.service.runDueChecks()
        #expect(world.vault.relockCount.value == relocks)

        world.advance(by: 1)
        await world.service.runDueChecks()
        #expect(world.vault.relockCount.value == relocks + 1)
        #expect(await world.service.folders().first?.state == .unlocked)

        world.vault.busyFolders.value = []
        world.advance(by: 30)
        await world.service.runDueChecks()
        #expect(await world.service.folders().first?.state == .locked)
    }

    /// Die Regel "nicht mehr in Benutzung": kein Finder-Fenster und keine offene Datei, dann
    /// läuft die Frist. Jede erneute Benutzung setzt sie zurück.
    @Test func idleTimeoutRunsOnlyWhileUnused() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        let service = world.service
        #expect(await service.dueChecks[folder.id] == nil)

        // Finder zeigt einen Unterordner, dann schliesst der Benutzer beide Fenster.
        await service.handle(FinderMessage.visibility(path: folder.path + "/sub", isVisible: true))
        await service.handle(FinderMessage.visibility(path: folder.path, isVisible: false))
        #expect(await service.dueChecks[folder.id] == nil)
        await service.handle(FinderMessage.visibility(path: folder.path + "/sub", isVisible: false))
        #expect(await service.dueChecks[folder.id] == TestWorld.start.addingTimeInterval(300))

        // Nach vier Minuten öffnet er den Ordner wieder: die Frist verfällt.
        world.advance(by: 240)
        await service.handle(FinderMessage.visibility(path: folder.path, isVisible: true))
        world.advance(by: 120)
        await service.runDueChecks()
        #expect(await service.folders().first?.state == .unlocked)

        // Fenster zu, aber eine App hält eine Datei offen: geprüft wird weiter, gesperrt nicht.
        await service.handle(FinderMessage.visibility(path: folder.path, isVisible: false))
        world.openFiles.value = [folder.path: ["Preview"]]
        world.advance(by: 300)
        await service.runDueChecks()
        #expect(await service.folders().first?.state == .unlocked)
        #expect(await service.autoLockStates[folder.id]?.hasOpenFiles == true)

        // Datei geschlossen: ab der nächsten Prüfung läuft die Frist neu, dann wird gesperrt.
        world.openFiles.value = [:]
        world.advance(by: 30)
        await service.runDueChecks()
        #expect(await service.folders().first?.state == .unlocked)
        world.advance(by: 299)
        await service.runDueChecks()
        #expect(await service.folders().first?.state == .unlocked)
        world.advance(by: 1)
        await service.runDueChecks()
        #expect(await service.folders().first?.state == .locked)
        #expect(world.lastBroadcast == [])
    }

    @Test func messagesForOtherPathsChangeNothing() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        await world.service.handle(FinderMessage.visibility(path: folder.path + " 2", isVisible: false))
        await world.service.handle(FinderMessage.visibility(path: "/somewhere/else", isVisible: false))
        #expect(await world.service.visiblePaths[folder.id] == [folder.path])
        #expect(await world.service.dueChecks.isEmpty)
    }

    /// Nach einem Neustart der Erweiterung gilt der Ordner als nicht sichtbar, und die App
    /// schickt die Liste der entsperrten Ordner erneut.
    @Test func helloResetsVisibilityAndRepublishes() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.unlockedFolder()
        let count = world.broadcasts.value.count

        await world.service.handle(FinderMessage.hello)
        #expect(world.broadcasts.value.count == count + 1)
        #expect(world.lastBroadcast == [folder.path])
        #expect(await world.service.dueChecks[folder.id] == TestWorld.start.addingTimeInterval(300))
    }

    /// Ohne laufende Erweiterung meldet niemand Sichtbarkeit: die Frist beginnt beim Entsperren.
    @Test func withoutFinderEventsTheTimeoutStartsAtUnlock() async throws {
        let world = try TestWorld()
        try await world.setUp()
        world.finderEvents.value = false
        let folder = try await world.unlockedFolder()
        #expect(await world.service.dueChecks[folder.id] == TestWorld.start.addingTimeInterval(300))
        world.advance(by: 300)
        await world.service.runDueChecks()
        #expect(await world.service.folders().first?.state == .locked)
    }

    @Test func changedSettingsRescheduleRunningTimeouts() async throws {
        let world = try TestWorld()
        try await world.setUp()
        world.finderEvents.value = false
        let folder = try await world.unlockedFolder()

        try await world.service.updateSettings { $0.idleLockMinutes = 1 }
        #expect(await world.service.dueChecks[folder.id] == TestWorld.start.addingTimeInterval(60))

        // Ausgeschaltet: die alte Prüfung läuft noch einmal ins Leere, gesperrt wird nicht.
        try await world.service.updateSettings { $0.idleLockEnabled = false }
        world.advance(by: 3600)
        await world.service.runDueChecks()
        #expect(await world.service.folders().first?.state == .unlocked)
        #expect(await world.service.dueChecks.isEmpty)

        try await world.service.updateSettings { $0.idleLockEnabled = true }
        await world.service.runDueChecks()
        #expect(await world.service.folders().first?.state == .locked)
    }

    @Test func dueCheckOfAVanishedFolderIsDropped() async throws {
        let world = try TestWorld()
        try await world.setUp()
        await world.service.injectDueCheck(for: UUID())
        await world.service.runDueChecks()
        #expect(await world.service.dueChecks.isEmpty)
    }
}

extension FolderService {
    /// Stellt eine fällige Prüfung für einen Ordner ein, den es nicht mehr gibt.
    func injectDueCheck(for id: UUID) {
        dueChecks[id] = environment.now()
    }
}
