import Foundation
import LatchFoldBridge
import LatchFoldCore
import LatchFoldCrypto
import LatchFoldEngine
import LatchFoldTestSupport
import Testing
@testable import LatchFoldAppKit

@Suite struct DisplayPathTests {
    private let home = "/Users/anna"

    @Test func homeBecomesATilde() {
        #expect(DisplayPath.short("/Users/anna/LatchFoldTest", home: home) == "~/LatchFoldTest")
        #expect(DisplayPath.short("/Users/anna", home: home) == "~")
        // Nur ein ganzer Ordnername zählt, und fremde Orte bleiben, wie sie sind.
        #expect(DisplayPath.short("/Users/annabel/Tax", home: home) == "/Users/annabel/Tax")
        #expect(DisplayPath.short("/Volumes/Stick/Tax", home: home) == "/Volumes/Stick/Tax")
        #expect(DisplayPath.short(FileManager.default.homeDirectoryForCurrentUser.path + "/Documents") == "~/Documents")
    }

    @Test func longPathsAreCutInTheMiddle() {
        let long = "/Users/anna/Documents/Clients/2026/Switzerland/Accounting/Tax"
        #expect(DisplayPath.short(long, home: home, limit: 30) == "~/…/Switzerland/Accounting/Tax")
        #expect(DisplayPath.short(long, home: home, limit: 16) == "~/…/Tax")
        #expect(DisplayPath.short(long, home: home, limit: 100) == "~/Documents/Clients/2026/Switzerland/Accounting/Tax")
        #expect(DisplayPath.short("/Volumes/Archive/Clients/2026/Tax", home: home, limit: 20) == "/…/Clients/2026/Tax")
        // Ein einzelner überlanger Name wird selbst gekürzt, der Anfang bleibt erkennbar.
        #expect(DisplayPath.short("/Users/anna/An extremely long folder name", home: home, limit: 16) == "~/…/An ext… name")
        #expect(DisplayPath.short("/Averyveryverylongsinglename", home: home, limit: 10) == "/…/Ave…ame")
        #expect(DisplayPath.short("/Users/anna/A/B", home: home, limit: 1) == "~/…/B")
        #expect(DisplayPath.short("~~~~~~~~~~~~", home: home, limit: 5) == "~~…~~")
        #expect(DisplayPath.short(long, home: home).count <= DisplayPath.defaultLimit)
    }
}

@Suite struct FailureReasonTests {
    @Test func translatesKnownErrors() {
        #expect(FailureReason(DiskImageError.inUse) == .inUse)
        #expect(FailureReason(VaultError.insufficientSpace(requiredBytes: 10, availableBytes: 5))
            == .insufficientSpace(requiredBytes: 10, availableBytes: 5))
        #expect(FailureReason(VaultError.destinationExists("/a")) == .destinationExists)
        #expect(FailureReason(VaultError.mountpointOccupied("/a")) == .destinationExists)
        #expect(FailureReason(VaultError.reservedName(".Trashes")) == .reservedName(".Trashes"))
        #expect(FailureReason(VaultError.specialFile(relativePath: "sub/pipe")) == .specialFile(relativePath: "sub/pipe"))
        #expect(FailureReason(VaultError.cannotRemoveOriginal(relativePath: "sub/a.txt", reason: .locked))
            == .cannotRemove(item: "sub/a.txt", obstacle: .locked))
        #expect(FailureReason(VaultError.cannotRemoveOriginal(relativePath: ".", reason: .protected))
            == .cannotRemove(item: nil, obstacle: .protected))
        #expect(FailureReason(VaultError.originalRemains(folder: "/a/Tax", remainder: "/a/.Tax.latchfold-original"))
            == .originalRemains(folderName: "Tax", remainder: "/a/.Tax.latchfold-original"))
        #expect(FailureReason(VaultError.volumeReplaced) == .volumeReplaced)
        #expect(FailureReason(VaultError.verificationFailed(relativePath: "a.txt")) == .verificationFailed)
        #expect(FailureReason(VaultError.sourceChanged) == .sourceChanged)
        #expect(FailureReason(VaultError.sourceInUse(processNames: ["Editor"])) == .inUse)
        #expect(FailureReason(VaultError.notAFolder("/a")) == .notAFolder)
        #expect(FailureReason(PasswordPolicyError.tooShort(minimum: 12)) == .passwordTooShort(minimum: 12))
        #expect(FailureReason(PasswordPolicyError.mismatch) == .passwordMismatch)
        #expect(FailureReason(FolderServiceError.folderOffline) == .offline)
        #expect(FailureReason(TestFailure.injected) == .other("injected"))
    }
}

@Suite struct NewPasswordInputTests {
    @Test func reportsProblemsOnlyOnceThereIsSomethingToJudge() {
        var input = NewPasswordInput()
        #expect(input.problem == nil && !input.isValid && input.strength == .weak)
        input.password = "short"
        #expect(input.problem == .tooShort(minimum: 12))
        input.password = "correct horse battery"
        #expect(input.problem == nil && !input.isValid)
        input.confirmation = "correct horse"
        #expect(input.problem == .mismatch && !input.isValid)
        input.confirmation = "correct horse battery"
        #expect(input.problem == nil && input.isValid)
        #expect(input.strength == PasswordPolicy.strength(of: "correct horse battery"))
    }
}

@Suite struct DirectorySizeTests {
    @Test func sumsTheAllocatedSpaceBelowADirectory() throws {
        let world = try TestWorld()
        let folder = try world.makeFolder()
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data(repeating: 1, count: 100_000).write(to: folder.appendingPathComponent("sub/b.bin"))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("link"), withDestinationURL: folder.appendingPathComponent("sub/b.bin")
        )
        let dense = DirectorySize.bytes(at: folder)
        #expect(dense >= 100_006 && dense < 200_000)

        // Eine Datei mit Lücke zählt mit dem, was sie belegt, nicht mit ihrer Länge.
        let sparse = try FileHandle(forWritingTo: folder.appendingPathComponent("a.txt"))
        try sparse.truncate(atOffset: 64 << 20)
        try sparse.close()
        #expect(DirectorySize.bytes(at: folder) < 1 << 20)
        #expect(DirectorySize.bytes(at: folder.appendingPathComponent("missing")) == 0)
    }
}

@Suite struct ProgressFractionTests {
    @Test func growsWithEveryStep() {
        #expect(ProgressFraction.of(.prepared, in: VaultStep.lockSequence) == 0.1)
        #expect(ProgressFraction.of(.sourceRemoved, in: VaultStep.lockSequence) == 1)
        #expect(ProgressFraction.of(.headerWritten, in: VaultStep.removeProtectionSequence) == 0)
    }
}

@Suite struct SharedConstantsTests {
    @Test func bridgeAndEngineAgreeOnThePackageExtension() {
        #expect(FinderState.packageExtension == VaultPackage.pathExtension)
    }
}

/// Die produktive Umgebung von Anfang bis Ende: Argon2id, Konfiguration unter einem Schlüssel
/// der Secure Enclave, echte Disk-Images. Alles in einem temporären Ordner.
@Suite(.enabled(if: SecureEnclaveKeyProvider.isAvailable))
struct LiveEnvironmentTests {
    @Test func locksOpensRelocksAndRemovesProtection() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("latchfold-engine-tests-app-" + UUID().uuidString, isDirectory: true)
            .standardizedFileURL
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Tax 2026", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("inhalt".utf8).write(to: folder.appendingPathComponent("a.txt"))

        let locations = StorageLocations(directory: root.appendingPathComponent("support", isDirectory: true))
        let broadcasts = Shared<[FolderStateBroadcast]>([])
        let refreshed = Shared<[String]>([])
        let environment = ServiceEnvironment.live(
            locations: locations,
            touchIDKeys: { _ in nil },
            finderEventsAvailable: { false },
            publish: { broadcast in broadcasts.update { $0.append(broadcast) } },
            refreshFinder: { paths in refreshed.update { $0.append(contentsOf: paths) } }
        )
        #expect(environment.kdfParameters == .argon2idDefault)
        #expect(abs(environment.now().timeIntervalSinceNow) < 5)
        #expect(!environment.scanOpenFiles(root).hasOpenFiles)
        #expect(environment.touchIDKeys("x") == nil)
        #expect(!environment.finderEventsAvailable())

        let service = FolderService(environment: environment)
        #expect(try await service.start().isEmpty)
        let password = "correct horse battery"
        try await service.setInitialAppPassword(password, confirmation: password)
        let vault = try await service.makeVault(
            password: password, confirmation: password, folderName: "Tax 2026", allowTouchID: true
        )
        #expect(!vault.touchIDEnabled)
        let locked = try await service.lock(folder: folder, vault: vault)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        // Das Journal des Sperrens war authentifiziert: sein Schlüssel liegt gewickelt neben der
        // Konfiguration, für seinen eigenen Zweck, und das Journal selbst ist wieder weg.
        let journalKey = HardwareConfigurationKeyStore(
            keys: SecureEnclaveKeyProvider(protection: .deviceOnly),
            record: FileBlobStore(url: locations.journalKey), purpose: .journal
        )
        #expect(try journalKey.loadKey()?.count == 32)
        #expect(try FileManager.default.contentsOfDirectory(atPath: locations.journal.path).isEmpty)

        // Auf der Disk liegt nur Chiffretext, und ein zweiter Dienst liest ihn wieder.
        let stored = try Data(contentsOf: locations.configuration)
        #expect(stored.range(of: Data("Tax 2026".utf8)) == nil)
        let second = FolderService(environment: environment)
        try await second.start()
        #expect(await second.folders().map(\.id) == [locked.id])

        guard case .granted(let grant, _) = try await service.authenticate(folder: locked.id, with: .password(password))
        else {
            Issue.record("the password was not accepted")
            return
        }
        let opened = try await service.open(grant)
        #expect(try String(contentsOf: opened.appendingPathComponent("a.txt"), encoding: .utf8) == "inhalt")
        // Der Test sperrt über `/var/...`, einen Pfad mit symbolischem Link. Geführt und gemeldet
        // wird der Ordner unter seinem aufgelösten Pfad, gefunden unter beiden.
        let canonical = FolderPath.canonical(folder.path)
        #expect(canonical.hasPrefix("/private/var/") && folder.path.hasPrefix("/var/"))
        #expect(locked.path == canonical && opened.path == canonical)
        #expect(broadcasts.value.last?.unlockedPaths == [canonical])
        #expect(refreshed.value.contains(canonical) && refreshed.value.contains(canonical + ".latchfold"))
        for path in [folder.path, canonical] {
            let url = try #require(BridgeRequest(action: .lockNow, path: path).url)
            #expect(await service.route(.url(url)) == .lockNow(folderID: locked.id))
        }
        #expect(try await service.lockNow(folder: locked.id) == .locked)
        #expect(!FileManager.default.fileExists(atPath: folder.path))

        try await service.removeProtection(grant)
        #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "inhalt")
        #expect(await service.folders().isEmpty)
    }
}

@Suite struct FolderTableLayoutTests {
    /// Zustand, Grösse und Aktionen bekommen ihren Inhalt plus Rand, Ordner und Ort den Rest.
    @Test func fixedColumnsFollowTheirContentAndTheRestIsShared() {
        let layout = FolderTableLayout(tableWidth: 699, state: 113.2, size: 43, actions: 138)
        #expect(layout.state == 134 && layout.size == 63 && layout.actions == 158)
        let shared = 699 - FolderTableLayout.chrome - 134 - 63 - 158
        #expect(layout.folder == (shared * 0.5).rounded(.down) && layout.location == shared - layout.folder)
        // Alle Spalten und ihre Abstände zusammen füllen die Tabelle genau.
        let used = layout.folder + layout.location + layout.state + layout.size + layout.actions
        #expect(used + FolderTableLayout.chrome == 699)
    }

    @Test func widerTablesGiveTheRoomToFolderAndLocation() {
        let narrow = FolderTableLayout(tableWidth: 699, state: 116, size: 43, actions: 94)
        let wide = FolderTableLayout(tableWidth: 959, state: 116, size: 43, actions: 94)
        #expect(wide.state == narrow.state && wide.size == narrow.size && wide.actions == narrow.actions)
        #expect(wide.folder + wide.location == narrow.folder + narrow.location + 260)
        #expect(wide.folder > narrow.folder && wide.location > narrow.location)
        #expect(wide.locationCharacterLimit > narrow.locationCharacterLimit)
        #expect(narrow.locationCharacterLimit == Int((narrow.location - 20) / 7.5))
    }

    /// Zu schmal für alles: Ordner und Ort behalten ihre Mindestbreite, die Tabelle rollt.
    @Test func keepsAMinimumWhenTheTableIsTooNarrow() {
        let layout = FolderTableLayout(tableWidth: 300, state: 120, size: 50, actions: 140)
        #expect(layout.folder == 100 && layout.location == 100)
        #expect(layout.locationCharacterLimit == 10)
    }
}
