import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldEngine
import Testing
@testable import LatchFoldAppKit

@Suite struct FolderServiceSettingsTests {
    @Test func initialAppPasswordCanOnlyBeSetOnce() async throws {
        let world = try TestWorld()
        try await world.service.start()
        #expect(await world.service.needsFirstRun)
        await #expect(throws: FolderServiceError.appPasswordNotSet) {
            try await world.service.verifyAppPassword(TestWorld.appPassword)
        }
        await #expect(throws: PasswordPolicyError.tooShort(minimum: 12)) {
            try await world.service.setInitialAppPassword("short", confirmation: "short")
        }
        await #expect(throws: PasswordPolicyError.mismatch) {
            try await world.service.setInitialAppPassword(TestWorld.appPassword, confirmation: "something else 1")
        }
        #expect(await world.service.needsFirstRun)

        try await world.service.setInitialAppPassword(TestWorld.appPassword, confirmation: TestWorld.appPassword)
        #expect(await !world.service.needsFirstRun)
        await #expect(throws: FolderServiceError.appPasswordAlreadySet) {
            try await world.service.setInitialAppPassword("another password", confirmation: "another password")
        }
        #expect(try await world.service.verifyAppPassword(TestWorld.appPassword) == .granted)
    }

    /// Dieselben Stufen wie bei Ordnern, aber nie ein Vernichten, auch wenn es für Ordner gilt.
    @Test func wrongAppPasswordsCountDownAndBlockButNeverDestroy() async throws {
        let world = try TestWorld()
        try await world.setUp()
        try await world.service.updateSettings { $0.lockoutPolicy = try! LockoutPolicy.standard.withDestroyThreshold(2) }
        for remaining in [4, 3, 2, 1] {
            #expect(try await world.service.verifyAppPassword("wrong password 1") == .wrongPassword(remainingAttempts: remaining))
        }
        let until = TestWorld.start.addingTimeInterval(3600)
        #expect(try await world.service.verifyAppPassword("wrong password 1") == .blocked(until: until))
        #expect(try await world.service.verifyAppPassword(TestWorld.appPassword) == .blocked(until: until))

        world.advance(by: 3600)
        #expect(try await world.service.verifyAppPassword(TestWorld.appPassword) == .granted)
        #expect(await world.service.configuration.appPasswordLockout == LockoutState())
    }

    @Test func changeAppPasswordNeedsTheCurrentOne() async throws {
        let world = try TestWorld()
        try await world.setUp()
        #expect(try await world.service.changeAppPassword(
            current: "wrong password 1", new: "a new password 1", confirmation: "a new password 1"
        ) == .wrongPassword(remainingAttempts: 4))
        #expect(try await world.service.verifyAppPassword(TestWorld.appPassword) == .granted)
        await #expect(throws: PasswordPolicyError.mismatch) {
            try await world.service.changeAppPassword(
                current: TestWorld.appPassword, new: "a new password 1", confirmation: "a new password 2"
            )
        }

        #expect(try await world.service.changeAppPassword(
            current: TestWorld.appPassword, new: "a new password 1", confirmation: "a new password 1"
        ) == .granted)
        #expect(try await world.service.verifyAppPassword("a new password 1") == .granted)
        #expect(try await world.service.verifyAppPassword(TestWorld.appPassword) == .wrongPassword(remainingAttempts: 4))
    }

    @Test func settingsAreSanitizedAndSaved() async throws {
        let world = try TestWorld()
        try await world.setUp()
        #expect(await world.service.settings() == AppSettings())
        let saved = try await world.service.updateSettings { $0.idleLockMinutes = 100_000 }
        #expect(saved.idleLockMinutes == 720)
        #expect(try world.store.load().settings.idleLockMinutes == 720)

        world.store.failsOnSave.value = true
        await #expect(throws: TestFailure.injected) { try await world.service.updateSettings { $0.betaChannel = true } }
    }
}

/// Eingehende URLs sind nicht vertrauenswürdig. Diese Tests halten fest, was daraus werden darf.
@Suite struct RequestRoutingTests {
    private func url(_ action: BridgeAction, _ path: String) throws -> IncomingRequest {
        .url(try #require(BridgeRequest(action: action, path: path).url))
    }

    @Test func beforeTheFirstRunEverythingLeadsToTheSetup() async throws {
        let world = try TestWorld()
        try await world.service.start()
        let folder = try world.makeFolder()
        #expect(await world.service.route(.launch) == .firstRun)
        #expect(await world.service.route(try url(.lock, folder.path)) == .firstRun)
        #expect(await world.service.route(.file(folder)) == .firstRun)
    }

    @Test func launchOpensTheSettings() async throws {
        let world = try TestWorld()
        try await world.setUp()
        #expect(await world.service.route(.launch) == .settings)
    }

    @Test(arguments: [
        "https://example.com/?path=/Users",
        "latchfold://destroy?path=/Users/test/Tax",
        "latchfold://lock",
        "latchfold://lock?path=/a&path=/b",
        "latchfold://remove-protection?path=/a&confirm=yes",
    ])
    func malformedURLsAreRejected(text: String) async throws {
        let world = try TestWorld()
        try await world.setUp()
        #expect(await world.service.route(.url(try #require(URL(string: text)))) == .rejected(.malformedURL))
    }

    @Test(arguments: BridgeAction.allCases)
    func relativeAndTraversingPathsAreRejectedForEveryAction(action: BridgeAction) async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try world.makeFolder()
        let route: (IncomingRequest) async -> Presentation = { await world.service.route($0) }
        #expect(await route(try url(action, "Tax 2026")) == .rejected(.relativePath))
        #expect(await route(try url(action, "~/Tax 2026")) == .rejected(.relativePath))
        #expect(await route(try url(action, "./Tax 2026")) == .rejected(.relativePath))
        for path in [
            folder.path + "/../Tax 2026",
            folder.path + "/sub/..",
            world.home.path + "/./Tax 2026",
            world.home.path + "//Tax 2026",
            folder.path + "//",
            "/..",
            folder.path + "\0/x",
            "/" + String(repeating: "a/", count: 600),
        ] {
            #expect(await route(try url(action, path)) == .rejected(.pathNotStandardized), "\(path)")
        }
    }

    @Test func validatedPathKeepsCleanPathsAndDropsOneTrailingSlash() throws {
        #expect(try FolderService.validatedPath("/") == "/")
        #expect(try FolderService.validatedPath("/Users/test/Tax 2026") == "/Users/test/Tax 2026")
        #expect(try FolderService.validatedPath("/Users/test/Tax 2026/") == "/Users/test/Tax 2026")
        #expect(try FolderService.validatedPath("/Users/test/..hidden/a.b") == "/Users/test/..hidden/a.b")
    }

    @Test func lockOpensTheWizardOnlyForPlainFolders() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let route: (IncomingRequest) async -> Presentation = { await world.service.route($0) }
        let folder = try world.makeFolder("Plain")
        #expect(await route(try url(.lock, folder.path)) == .lockWizard(folder: folder))
        #expect(await route(try url(.lock, folder.path + "/")) == .lockWizard(folder: folder))

        // Datei, fehlender Pfad, symbolischer Link auf einen Ordner.
        #expect(await route(try url(.lock, folder.path + "/a.txt")) == .rejected(.notADirectory))
        #expect(await route(try url(.lock, world.home.path + "/missing")) == .rejected(.notADirectory))
        let link = world.home.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
        #expect(await route(try url(.lock, link.path)) == .rejected(.notADirectory))
    }

    @Test func lockRejectsProtectedAndForbiddenPlaces() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let route: (IncomingRequest) async -> Presentation = { await world.service.route($0) }
        let locked = try await world.lockFolder("Locked").summary
        let unlocked = try await world.unlockedFolder("Open")
        try FileManager.default.createDirectory(
            atPath: unlocked.path + "/sub", withIntermediateDirectories: true
        )

        #expect(await route(try url(.lock, world.package("Locked").url.path)) == .rejected(.alreadyProtected))
        #expect(await route(try url(.lock, unlocked.path)) == .rejected(.alreadyProtected))
        #expect(await route(try url(.lock, unlocked.path + "/sub")) == .rejected(.insideProtectedFolder))
        #expect(locked.state == .locked)

        let library = try world.makeFolder("Library")
        try FileManager.default.createDirectory(atPath: library.path + "/Application Support", withIntermediateDirectories: true)
        for path in ["/", world.home.path, world.home.deletingLastPathComponent().path, library.path,
                     library.path + "/Application Support"] {
            #expect(await route(try url(.lock, path)) == .rejected(.forbiddenLocation), "\(path)")
        }
    }

    @Test func lockNowOnlyForRegisteredUnlockedFolders() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let route: (IncomingRequest) async -> Presentation = { await world.service.route($0) }
        let plain = try world.makeFolder("Plain")
        let locked = try await world.lockFolder("Locked").summary
        let unlocked = try await world.unlockedFolder("Open")

        #expect(await route(try url(.lockNow, plain.path)) == .rejected(.notRegistered))
        #expect(await route(try url(.lockNow, world.home.path + "/missing")) == .rejected(.notRegistered))
        #expect(await route(try url(.lockNow, locked.path)) == .rejected(.notUnlocked))
        #expect(await route(try url(.lockNow, world.package("Locked").url.path)) == .rejected(.notUnlocked))
        #expect(await route(try url(.lockNow, unlocked.path)) == .lockNow(folderID: unlocked.id))
        // Entschieden ist damit nur, was geschehen darf. Gesperrt hat `route` nichts.
        #expect(await world.service.folders().first { $0.id == unlocked.id }?.state == .unlocked)
    }

    /// Passwort ändern, neue Codes, Schutz entfernen: aus der URL wird nur ein Panel, das
    /// zuerst das Passwort verlangt. Am Ordner ändert sich nichts.
    @Test(arguments: [
        (BridgeAction.changePassword, FolderPurpose.changePassword),
        (.newRecoveryCodes, .newRecoveryCodes),
        (.removeProtection, .removeProtection),
    ])
    func sensitiveActionsOnlyOpenThePanel(action: BridgeAction, purpose: FolderPurpose) async throws {
        let world = try TestWorld()
        try await world.setUp()
        let route: (IncomingRequest) async -> Presentation = { await world.service.route($0) }
        let locked = try await world.lockFolder("Locked").summary
        let unlocked = try await world.unlockedFolder("Open")
        let header = try world.package("Locked").readHeader()
        let configuration = await world.service.configuration

        #expect(await route(try url(action, world.package("Locked").url.path)) == .folderPanel(purpose, folder: locked))
        #expect(await route(try url(action, locked.path)) == .folderPanel(purpose, folder: locked))
        guard case .folderPanel(purpose, let shown) = await route(try url(action, unlocked.path)) else {
            Issue.record("expected the panel for the unlocked folder")
            return
        }
        #expect(shown.id == unlocked.id && shown.state == .unlocked)
        #expect(await route(try url(action, try world.makeFolder("Plain").path)) == .rejected(.notRegistered))

        #expect(try world.package("Locked").readHeader() == header)
        #expect(world.exists(world.package("Locked").url) && world.exists(world.package("Open").url))
        #expect(await world.service.configuration == configuration)
    }

    @Test func offlineFoldersAreRejected() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let folder = try await world.lockFolder().summary
        try FileManager.default.removeItem(at: world.package().url)
        #expect(await world.service.route(try url(.changePassword, folder.path)) == .rejected(.offline))
        #expect(await world.service.route(.file(world.package().url)) == .rejected(.offline))
    }

    @Test func doubleClickedPackageAsksForThePasswordOrRevealsTheOpenFolder() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let route: (IncomingRequest) async -> Presentation = { await world.service.route($0) }
        let locked = try await world.lockFolder("Locked").summary
        let unlocked = try await world.unlockedFolder("Open")

        #expect(await route(.file(world.package("Locked").url)) == .folderPanel(.open, folder: locked))
        #expect(await route(.file(world.package("Open").url)) == .reveal(URL(fileURLWithPath: unlocked.path)))
        #expect(await route(.file(try world.makeFolder("Plain"))) == .rejected(.notAPackage))
        #expect(await route(.file(try #require(URL(string: "https://example.com/x.latchfold")))) == .rejected(.malformedURL))
        #expect(await route(.file(URL(fileURLWithPath: locked.path + "/../Locked.latchfold")))
            == .rejected(.pathNotStandardized))
    }

    /// Ein Paket von einem anderen Mac steht noch nicht im Register. Es wird aufgenommen,
    /// sofern sein Header lesbar ist.
    @Test func unknownPackagesAreAdoptedIfTheyAreReal() async throws {
        let world = try TestWorld()
        try await world.setUp()
        let other = try TestWorld()
        try await other.setUp()
        try await other.lockFolder("Fremd")
        let foreign = other.package("Fremd").url

        guard case .folderPanel(.open, let adopted) = await world.service.route(.file(foreign)) else {
            Issue.record("expected the unlock panel")
            return
        }
        #expect(adopted.name == "Fremd" && adopted.state == .locked)
        #expect(await world.service.folders().map(\.id) == [adopted.id])
        #expect(await world.service.route(try url(.changePassword, foreign.path))
            == .folderPanel(.changePassword, folder: adopted))

        let fake = world.home.appendingPathComponent("Fake.latchfold", isDirectory: true)
        try FileManager.default.createDirectory(at: fake, withIntermediateDirectories: true)
        #expect(await world.service.route(.file(fake)) == .rejected(.notAPackage))
        #expect(await world.service.route(try url(.removeProtection, fake.path)) == .rejected(.notAPackage))
        #expect(await world.service.folders().count == 1)
    }
}
