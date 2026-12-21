import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldEngine

/// Rechte und Zugriffsliste eines Ordners, wie ein anderes Konto sie anträfe.
private func access(of url: URL) throws -> RootAttributes.Access {
    try RootAttributes.Access.read(at: url)
}

/// Echte Werkzeuge. Vor jedem Aufruf sieht der Test den Befehl, also den Zustand, in dem das
/// Werkzeug zu arbeiten beginnt.
private struct ObservingRunner: CommandRunning {
    let before: @Sendable (Command) -> Void

    func run(_ command: Command) throws -> CommandResult {
        before(command)
        return try ProcessCommandRunner().run(command)
    }
}

/// Was an einem Ordner stand, mit dem Augenblick, in dem es gelesen wurde.
private struct Sighting: Equatable, CustomStringConvertible {
    let moment: String
    let mode: UInt16?
    let hasList: Bool

    init(_ moment: String, at url: URL) {
        let found = try? RootAttributes.Access.read(at: url)
        self.moment = moment
        mode = found?.mode
        hasList = found?.accessControlList != nil
    }

    /// Nur für den Besitzer offen.
    var isPrivate: Bool { mode == 0o700 && !hasList }

    var description: String { "\(moment): \(mode.map { String($0, radix: 8) } ?? "fehlt")\(hasList ? " mit Liste" : "")" }
}

/// Meldet, was nicht nur für den Besitzer offen war. Leer heisst: alles in Ordnung.
private func open(_ sightings: [Sighting]) -> [Sighting] {
    sightings.filter { !$0.isPrivate }
}

private func isAttach(_ command: Command) -> Bool {
    command.arguments.contains("attach")
}

private func isCopy(_ command: Command) -> Bool {
    command.executable == SystemTool.ditto
}

/// Wo Klartext liegt, bevor der Ordner seine endgültigen Rechte hat, kommt kein anderes Konto
/// hinein: weder beim Sperren noch beim Entsperren noch beim Entschützen.
@Suite(.serialized) struct PrivateDirectoryFlowTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let mode: mode_t
        let kind: ToolKind

        var testDescription: String { "\(String(mode, radix: 8)) \(kind.rawValue)" }

        static let all = [mode_t(0o700), 0o755].flatMap { mode in ToolKind.allCases.map { Case(mode: mode, kind: $0) } }
    }

    @Test(arguments: Case.all)
    func lockKeepsStagingMountpointAndVolumeRootClosed(_ testCase: Case) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            #expect(chmod(folder.path, testCase.mode) == 0)
            let vault = try TestVault.shared.get()
            let entry = JournalEntry(operation: .lock, package: VaultPackage(protecting: folder))
            let staging = entry.stagingURL
            let mountpoint = entry.mountpointURL

            let seen = Recorded<Sighting>()
            let copies = Recorded<String>()
            let runner = ObservingRunner { command in
                if isAttach(command) {
                    seen.append(Sighting("staging before attach", at: staging))
                    seen.append(Sighting("mountpoint before attach", at: mountpoint))
                }
                if isCopy(command) {
                    copies.append(command.arguments.last ?? "")
                    seen.append(Sighting("staging at first copy", at: staging))
                    seen.append(Sighting("volume root at first copy", at: mountpoint))
                }
            }
            let engine = sandbox.engine(images: testCase.kind.tool(runner: runner))
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { step in
                // Bis zum Aushängen liegt der Klartext unter dem Ordner des entstehenden Pakets.
                if [VaultStep.imageCreated, .imageAttached, .contentCopied, .contentVerified].contains(step) {
                    seen.append(Sighting("staging at \(step.rawValue)", at: staging))
                }
                if [VaultStep.imageAttached, .contentCopied, .contentVerified].contains(step) {
                    #expect(MountTable.isMountpoint(mountpoint))
                    seen.append(Sighting("volume root at \(step.rawValue)", at: mountpoint))
                }
            }

            #expect(copies.value == [mountpoint.path])
            // `diskutil` hängt schon beim Anlegen einmal ein, deshalb die Augenblicke, nicht ihre Zahl.
            #expect(Set(seen.value.map(\.moment)) == [
                "staging before attach", "mountpoint before attach", "staging at imageCreated",
                "staging at imageAttached", "volume root at imageAttached",
                "staging at first copy", "volume root at first copy",
                "staging at contentCopied", "volume root at contentCopied",
                "staging at contentVerified", "volume root at contentVerified",
            ], "\(seen.value)")
            #expect(open(seen.value).isEmpty, "\(seen.value)")
            // Das Paket hält nur Verschlüsseltes und bleibt, wie es angelegt wurde.
            #expect(try access(of: package.url) == PrivateDirectory.access)

            // Am Ende trägt die Wurzel des Volumes wieder, was das Original trug.
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try access(of: folder) == RootAttributes.Access(mode: UInt16(testCase.mode), accessControlList: nil))
            try engine.relock(package: package)
        }
    }

    @Test(arguments: Case.all)
    func unlockCreatesItsMountpointClosed(_ testCase: Case) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            #expect(chmod(folder.path, testCase.mode) == 0)
            let vault = try TestVault.shared.get()
            let package = try sandbox.engine(images: testCase.kind.tool)
                .lock(folder: folder, header: vault.header, folderKey: vault.folderKey)

            let seen = Recorded<Sighting>()
            let runner = ObservingRunner { command in
                if isAttach(command) {
                    #expect(!MountTable.isMountpoint(folder))
                    seen.append(Sighting("mountpoint before attach", at: folder))
                }
            }
            let engine = sandbox.engine(images: testCase.kind.tool(runner: runner))
            try engine.unlock(package: package, folderKey: vault.folderKey)

            #expect(!seen.value.isEmpty)
            #expect(open(seen.value).isEmpty, "\(seen.value)")
            // Eingehängt gelten die Rechte des Ordners, wie er gesperrt wurde.
            #expect(try access(of: folder) == RootAttributes.Access(mode: UInt16(testCase.mode), accessControlList: nil))
            try engine.relock(package: package)
            #expect(!exists(folder))
        }
    }

    /// Ein Volume aus einer früheren Version kann an der Wurzel 0755 tragen. Das ist der Ordner,
    /// wie der Benutzer ihn hatte, und bleibt so. Der Ordner, an dem es hängt, ist trotzdem zu.
    @Test func unlockLeavesTheRootOfAnOlderVolumeAsItIs() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            #expect(chmod(folder.path, 0o700) == 0)
            let vault = try TestVault.shared.get()
            let plain = sandbox.engine()
            let package = try plain.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try plain.unlock(package: package, folderKey: vault.folderKey)
            #expect(chmod(folder.path, 0o755) == 0)
            try plain.relock(package: package)

            let seen = Recorded<Sighting>()
            let runner = ObservingRunner { command in
                if isAttach(command) { seen.append(Sighting("mountpoint before attach", at: folder)) }
            }
            let engine = sandbox.engine(images: DiskImageTools.preferred(runner: runner))
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(!seen.value.isEmpty)
            #expect(open(seen.value).isEmpty, "\(seen.value)")
            #expect(try access(of: folder) == RootAttributes.Access(mode: 0o755, accessControlList: nil))
            try engine.relock(package: package)
        }
    }

    @Test(arguments: Case.all)
    func removeProtectionKeepsTheCopyClosedUntilTheLastStep(_ testCase: Case) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            #expect(chmod(folder.path, testCase.mode) == 0)
            let original = try access(of: folder)
            let vault = try TestVault.shared.get()
            let package = try sandbox.engine(images: testCase.kind.tool)
                .lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            let entry = JournalEntry(operation: .removeProtection, package: package)
            let staging = entry.stagingURL
            let mountpoint = entry.mountpointURL

            let seen = Recorded<Sighting>()
            let copies = Recorded<String>()
            let runner = ObservingRunner { command in
                if isAttach(command) {
                    seen.append(Sighting("mountpoint before attach", at: mountpoint))
                }
                if isCopy(command) {
                    if copies.value.isEmpty { seen.append(Sighting("staging at first copy", at: staging)) }
                    copies.append(command.arguments.last ?? "")
                }
            }
            let engine = sandbox.engine(images: testCase.kind.tool(runner: runner))
            try engine.removeProtection(package: package, folderKey: vault.folderKey) { step in
                switch step {
                case .contentCopied, .contentVerified, .imageDetached, .committed:
                    seen.append(Sighting("staging at \(step.rawValue)", at: staging))
                case .published, .sourceRemoved:
                    // Die Kopie steht jetzt an ihrem Ort, die Rechte des Originals folgen erst.
                    #expect(!exists(staging))
                    seen.append(Sighting("folder at \(step.rawValue)", at: folder))
                default:
                    break
                }
            }

            #expect(copies.value.allSatisfy { $0.hasPrefix(staging.path + "/") } && !copies.value.isEmpty)
            #expect(seen.value.count == 8, "\(seen.value)")
            #expect(open(seen.value).isEmpty, "\(seen.value)")
            #expect(try access(of: folder) == original)
            #expect(original.mode == UInt16(testCase.mode))
        }
    }

    /// Absturz beim Entschützen, solange die Kopie noch nicht geprüft ist: sie liegt mit dem
    /// Klartext da, bis der nächste Start sie verwirft, und so lange kommt niemand hinein.
    @Test(arguments: [VaultStep.contentCopied, .contentVerified, .imageDetached])
    func interruptedRemovalLeavesTheCopyClosed(step: VaultStep) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            #expect(chmod(folder.path, 0o755) == 0)
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)

            let entry = try engine.prepareRemoval(of: package)
            #expect(throws: Interrupted(step: step)) {
                try engine.runRemoval(entry, folderKey: vault.folderKey, progress: StepRecorder(failingAt: step).handle)
            }
            #expect(exists(entry.stagingURL.appendingPathComponent("a.txt")))
            #expect(try access(of: entry.stagingURL) == PrivateDirectory.access)

            let journalFile = sandbox.journal.file(for: entry)
            #expect(try sandbox.engine().recoverPendingOperations() == [RecoveryReport(journal: journalFile, outcome: .rolledBack)])
            #expect(!exists(entry.stagingURL) && !exists(folder) && package.isComplete)
        }
    }

    /// Absturz, nachdem die Kopie an ihrem Ort steht: der Ordner ist da, aber zu, bis der
    /// nächste Start die Rechte des Originals setzt.
    @Test(arguments: [VaultStep.published, .sourceRemoved])
    func interruptedRemovalLeavesTheRestoredFolderClosedUntilRecovery(step: VaultStep) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            #expect(chmod(folder.path, 0o755) == 0)
            let original = try access(of: folder)
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)

            let entry = try engine.prepareRemoval(of: package)
            #expect(throws: Interrupted(step: step)) {
                try engine.runRemoval(entry, folderKey: vault.folderKey, progress: StepRecorder(failingAt: step).handle)
            }
            #expect(exists(folder.appendingPathComponent("a.txt")))
            #expect(try access(of: folder) == PrivateDirectory.access)

            let journalFile = sandbox.journal.file(for: entry)
            #expect(try sandbox.engine().recoverPendingOperations() == [RecoveryReport(journal: journalFile, outcome: .completed)])
            #expect(try access(of: folder) == original)
        }
    }

    /// Ein leerer Ordner am Einhängepunkt im Paket, etwa von einer früheren Version mit 0755,
    /// wird nicht übernommen, sondern neu und zu angelegt.
    @Test func removalReplacesALeftoverMountpoint() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let vault = try TestVault.shared.get()
            let package = try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            let mountpoint = JournalEntry(operation: .removeProtection, package: package).mountpointURL
            #expect(mkdir(mountpoint.path, 0o755) == 0 && chmod(mountpoint.path, 0o755) == 0)

            let seen = Recorded<Sighting>()
            let runner = ObservingRunner { command in
                if isAttach(command) { seen.append(Sighting("mountpoint before attach", at: mountpoint)) }
            }
            try sandbox.engine(images: DiskImageTools.preferred(runner: runner))
                .removeProtection(package: package, folderKey: vault.folderKey)
            #expect(seen.value.count == 1 && open(seen.value).isEmpty, "\(seen.value)")
            #expect(try access(of: folder) == RootAttributes.Access(mode: 0o755, accessControlList: nil))
        }
    }
}

@Suite struct PrivateDirectoryTests {
    @Test func createdForTheOwnerOnly() throws {
        try withSandbox { sandbox in
            let directory = sandbox.url("privat")
            try PrivateDirectory.create(at: directory)
            #expect(try SystemCall.status(of: directory.path).st_mode & 0o7777 == 0o700)
            #expect(try access(of: directory) == PrivateDirectory.access)
        }
    }

    /// Der Name steht auf der Disk, wie `FileManager` ihn anlegen würde.
    @Test func nameIsWrittenAsFileManagerWould() throws {
        try withSandbox { sandbox in
            try PrivateDirectory.create(at: sandbox.url("Vertr\u{00E4}ge"))
            try FileManager.default.createDirectory(at: sandbox.url("vergleich/Vertr\u{00E4}ge"), withIntermediateDirectories: true)
            #expect(try exactNames(below: sandbox.root).contains(exactNames(below: sandbox.url("vergleich"))[0]))
        }
    }

    /// Eine vererbte Zugriffsliste liesse andere Konten trotz Rechten 0700 hinein.
    @Test func takesNoAccessListFromItsParent() throws {
        try withSandbox { sandbox in
            try AccessList.add("everyone allow list,search,file_inherit,directory_inherit", to: sandbox.root)
            let probe = sandbox.url("probe")
            try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false)
            #expect(AccessControlList.read(at: probe.path) != nil)

            let directory = sandbox.url("privat")
            try PrivateDirectory.create(at: directory)
            #expect(try access(of: directory) == PrivateDirectory.access)
        }
    }

    @Test func refusesWhatAlreadyExistsAndLeavesIt() throws {
        try withSandbox { sandbox in
            let directory = sandbox.url("offen")
            #expect(mkdir(directory.path, 0o755) == 0 && chmod(directory.path, 0o755) == 0)
            let refusal = #expect(throws: NSError.self) { try PrivateDirectory.create(at: directory) }
            #expect(refusal?.domain == NSPOSIXErrorDomain && refusal?.code == Int(EEXIST))
            let kept = try access(of: directory)
            #expect(kept == RootAttributes.Access(mode: 0o755, accessControlList: nil))
            #expect(throws: (any Error).self) { try PrivateDirectory.create(at: sandbox.url("fehlt/privat")) }
        }
    }

    @Test func closesAnOpenFolder() throws {
        try withSandbox { sandbox in
            let directory = sandbox.url("offen")
            #expect(mkdir(directory.path, 0o777) == 0 && chmod(directory.path, 0o1777) == 0)
            try AccessList.add(AccessList.read, to: directory)
            try PrivateDirectory.close(directory)
            #expect(try access(of: directory) == PrivateDirectory.access)
            #expect(throws: (any Error).self) { try PrivateDirectory.close(sandbox.url("fehlt")) }
        }
    }
}
