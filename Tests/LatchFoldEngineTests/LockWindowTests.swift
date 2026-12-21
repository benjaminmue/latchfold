import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldEngine

/// Eine Änderung am Ordner, wie sie ein anderes Programm während des Sperrens vornimmt.
enum SourceChange: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case newFile
    case newFileDeepInside
    case append
    case rewriteInPlace
    case atomicReplace
    case delete
    case rename
    case permissions
    case emptyFolderFilled

    var testDescription: String { rawValue }

    func apply(to folder: URL) throws {
        let files = FileManager.default
        let file = folder.appendingPathComponent("a.txt")
        switch self {
        case .newFile:
            try Data("late".utf8).write(to: folder.appendingPathComponent("late.txt"))
        case .newFileDeepInside:
            try Data("late".utf8).write(to: folder.appendingPathComponent("sub/deep/late.txt"))
        case .append:
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("late".utf8))
            try handle.close()
        case .rewriteInPlace:
            // Gleiche Länge, anderer Inhalt: an der Grösse ist nichts zu sehen.
            let length = try Data(contentsOf: file).count
            let handle = try FileHandle(forWritingTo: file)
            try handle.write(contentsOf: Data(repeating: UInt8(ascii: "z"), count: length))
            try handle.close()
        case .atomicReplace:
            // Wie die meisten Programme speichern: neue Datei, dann über die alte umbenannt.
            try Data("saved again".utf8).write(to: file, options: .atomic)
        case .delete:
            try files.removeItem(at: folder.appendingPathComponent("sub/b.bin"))
        case .rename:
            try files.moveItem(at: file, to: folder.appendingPathComponent("renamed.txt"))
        case .permissions:
            try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        case .emptyFolderFilled:
            try Data("late".utf8).write(to: folder.appendingPathComponent("empty/late.txt"))
        }
    }
}

/// Schreibt aus einem eigenen Thread Zeile um Zeile in eine Datei, jedes Mal über den Pfad, und
/// zählt, was gelungen ist. Genau so viele Zeilen müssen am Ende in der Datei stehen.
final class LineAppender: @unchecked Sendable {
    private let file: URL
    private let lock = NSLock()
    private var succeeded = 0
    private var stopping = false
    private var thread: Thread?
    private let finished = DispatchSemaphore(value: 0)

    init(file: URL) {
        self.file = file
    }

    var written: Int { lock.withLock { succeeded } }

    func start() {
        let thread = Thread { [self] in
            while !lock.withLock({ stopping }) {
                if (try? appendLine()) != nil {
                    lock.withLock { succeeded += 1 }
                }
                usleep(1000)
            }
            finished.signal()
        }
        self.thread = thread
        thread.start()
    }

    private func appendLine() throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("line\n".utf8))
    }

    func stop() {
        lock.withLock { stopping = true }
        finished.wait()
    }
}

/// Das Fenster zwischen dem Vergleich der Kopie und dem Löschen des Klartexts: aushängen,
/// Header, Journal, veröffentlichen. Ändert sich der Ordner in dieser Zeit, darf er nicht
/// gelöscht werden. Er bleibt mit allem, was inzwischen darin steht, und das Paket verschwindet.
@Suite(.serialized) struct LockWindowTests {
    /// Schritte, nach denen die Kopie schon geprüft und das Original noch da ist.
    static let window: [VaultStep] = [.contentVerified, .imageDetached, .headerWritten, .committed, .published]

    /// Der Ordner steht an seinem Ort mit dem erwarteten Inhalt, und sonst ist nichts übrig:
    /// kein Paket, keine Kopie, kein zur Seite gerücktes Original, kein Journal.
    private func expectRolledBack(_ sandbox: Sandbox, folder: URL, content: TreeManifest) throws {
        #expect(try contents(of: folder) == content)
        let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted()
        #expect(names.filter { $0 != "journal" } == [folder.lastPathComponent])
        try #expect(sandbox.journal.pendingFiles().isEmpty)
        #expect(!MountTable.isMountpoint(folder))
    }

    /// Sperrt bis zu `step` und bricht dort ab, ohne aufzuräumen: der Zustand nach einem Absturz.
    private func crashedLock(_ sandbox: Sandbox, folder: URL, at step: VaultStep) throws -> LockPlan {
        let engine = sandbox.engine()
        let vault = try TestVault.shared.get()
        let plan = try engine.prepareLock(of: folder, header: vault.header, folderKey: vault.folderKey)
        #expect(throws: Interrupted(step: step)) {
            try engine.runLock(
                plan, header: vault.header, folderKey: vault.folderKey, progress: StepRecorder(failingAt: step).handle
            )
        }
        return plan
    }

    /// Ein anderer Prozess schreibt in den Ordner, nachdem die Kopie geprüft ist: er hängt an
    /// eine Datei an und legt eine neue an. Beides steht danach im Ordner.
    @Test(arguments: window)
    func anotherProcessWritingAfterTheCheckLosesNothing(step: VaultStep) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let vault = try TestVault.shared.get()
            let before = try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8)
            var afterChange: TreeManifest?

            #expect(throws: VaultError.sourceChanged) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { reached in
                    guard reached == step else { return }
                    let writer = Process()
                    writer.executableURL = URL(fileURLWithPath: "/bin/sh")
                    writer.arguments = ["-c", #"printf late >> "$0/a.txt" && printf new > "$0/late.txt""#, folder.path]
                    try writer.run()
                    writer.waitUntilExit()
                    #expect(writer.terminationStatus == 0)
                    afterChange = try contents(of: folder)
                }
            }
            try expectRolledBack(sandbox, folder: folder, content: try #require(afterChange))
            #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == before + "late")
            #expect(try String(contentsOf: folder.appendingPathComponent("late.txt"), encoding: .utf8) == "new")

            // "Versuche es erneut": ohne weitere Änderung gelingt das Sperren.
            let package = try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try sandbox.engine().removeProtection(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: folder) == afterChange)
        }
    }

    /// Jede Art von Änderung fällt auf, auch eine, die weder Zahl noch Grösse der Dateien berührt.
    @Test(arguments: SourceChange.allCases)
    func everyKindOfChangeKeepsTheFolder(change: SourceChange) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let vault = try TestVault.shared.get()
            var afterChange: TreeManifest?

            #expect(throws: VaultError.sourceChanged) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { reached in
                    guard reached == .headerWritten else { return }
                    try change.apply(to: folder)
                    afterChange = try contents(of: folder)
                }
            }
            try expectRolledBack(sandbox, folder: folder, content: try #require(afterChange))
        }
    }

    /// Ein Thread schreibt vom Ende der Prüfung an ohne Pause weiter, bis das Sperren
    /// zurückkehrt. Jede Zeile, deren Schreiben gelang, steht danach in der Datei.
    @Test func continuousWriterLosesNoLine() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let vault = try TestVault.shared.get()
            let log = folder.appendingPathComponent("log.txt")
            try Data().write(to: log)
            let appender = LineAppender(file: log)

            let error = #expect(throws: VaultError.self) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { reached in
                    guard reached == .contentVerified else { return }
                    appender.start()
                    while appender.written == 0 { usleep(500) }
                }
            }
            appender.stop()
            switch error {
            case .sourceChanged, .sourceInUse: break
            default: Issue.record("unexpected error \(String(describing: error))")
            }
            let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
            #expect(appender.written > 0)
            #expect(lines.count == appender.written)
            #expect(lines.allSatisfy { $0 == "line" })
            try expectRolledBack(sandbox, folder: folder, content: try contents(of: folder))
        }
    }

    /// Ein Programm öffnet während des Sperrens eine Datei zum Schreiben und schreibt noch
    /// nichts. An den Dateien ist nichts zu sehen, aber der Deskriptor schriebe auch in den
    /// umbenannten Ordner. Deshalb bleibt der Ordner, und der Fehler nennt das Programm.
    @Test func handleOpenedDuringTheWindowKeepsTheFolder() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            var handle: FileHandle?

            let error = #expect(throws: VaultError.self) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { reached in
                    if reached == .headerWritten {
                        handle = try FileHandle(forWritingTo: folder.appendingPathComponent("a.txt"))
                    }
                }
            }
            guard case .sourceInUse(let processNames) = error else {
                Issue.record("unexpected error \(String(describing: error))")
                return
            }
            #expect(processNames == [OpenFileScanner.name(of: getpid())])
            try expectRolledBack(sandbox, folder: folder, content: original)

            // Was das Programm danach durch denselben Deskriptor schreibt, landet im Ordner.
            let open = try #require(handle)
            try open.seekToEnd()
            try open.write(contentsOf: Data("written later".utf8))
            try open.close()
            let text = try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8)
            #expect(text.hasSuffix("written later"))
        }
    }

    /// Hält schon vor dem Sperren ein Programm etwas offen, beginnt der Vorgang gar nicht.
    @Test func openFileBeforeLockingIsRefusedEarly() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let handle = try FileHandle(forReadingFrom: folder.appendingPathComponent("sub/b.bin"))
            defer { try? handle.close() }
            let recorder = StepRecorder()

            #expect(throws: VaultError.sourceInUse(processNames: [OpenFileScanner.name(of: getpid())])) {
                try sandbox.engine().lock(
                    folder: folder, header: vault.header, folderKey: vault.folderKey, progress: recorder.handle
                )
            }
            #expect(recorder.steps.isEmpty)
            try expectRolledBack(sandbox, folder: folder, content: original)
        }
    }

    /// Die Engine fragt zweimal nach offenen Dateien: vor dem Sperren am Ordner und unmittelbar
    /// vor dem Löschen am zur Seite gerückten Original. Meldet die zweite Frage ein Programm,
    /// wird nichts gelöscht.
    @Test func openFilesAreAskedBeforeLockingAndBeforeDeleting() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let retired = sandbox.url(".Tax 2026.latchfold-original")

            let asked = Recorded<String>()
            let busyAtTheEnd = sandbox.engine(openFiles: { url in
                asked.append(url.path)
                return OpenFilesReport(processNames: url.path == retired.path ? ["Editor", "Viewer"] : [])
            })
            #expect(throws: VaultError.sourceInUse(processNames: ["Editor", "Viewer"])) {
                try busyAtTheEnd.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            #expect(asked.value == [folder.path, retired.path])
            try expectRolledBack(sandbox, folder: folder, content: original)

            let askedAgain = Recorded<String>()
            let quiet = sandbox.engine(openFiles: { url in
                askedAgain.append(url.path)
                return OpenFilesReport(processNames: [])
            })
            let package = try quiet.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(askedAgain.value == [folder.path, retired.path])
            #expect(!exists(folder) && !exists(retired) && package.isComplete)
        }
    }

    /// Absturz nach dem Vermerk "geprüft", dann ändert sich der Ordner, dann der nächste Start:
    /// der Ordner bleibt mit der Änderung, die Kopie verschwindet, das Journal ist erledigt.
    @Test(arguments: [VaultStep.committed, .published])
    func changeBetweenCrashAndRestartKeepsTheFolder(step: VaultStep) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let plan = try crashedLock(sandbox, folder: folder, at: step)
            let journalFile = sandbox.journal.file(for: plan.entry)
            try Data("written after the crash".utf8).write(to: folder.appendingPathComponent("new.txt"))
            let changed = try contents(of: folder)

            #expect(try sandbox.engine().recoverPendingOperations() == [
                RecoveryReport(journal: journalFile, outcome: .rolledBack),
            ])
            try expectRolledBack(sandbox, folder: folder, content: changed)
            try #expect(sandbox.engine().recoverPendingOperations().isEmpty)
        }
    }

    /// Absturz, nachdem das Original schon zur Seite gerückt war. Unverändert wird es beim
    /// nächsten Start gelöscht, verändert kehrt es an seinen Ort zurück.
    @Test(arguments: [false, true])
    func crashAfterMovingTheOriginalAsideIsRecovered(changed: Bool) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let plan = try crashedLock(sandbox, folder: folder, at: .published)
            let journalFile = sandbox.journal.file(for: plan.entry)
            try FileManager.default.moveItem(at: folder, to: plan.entry.retiredSourceURL)
            if changed {
                try SourceChange.append.apply(to: plan.entry.retiredSourceURL)
            }
            let expected = try contents(of: plan.entry.retiredSourceURL)

            let engine = sandbox.engine()
            #expect(try engine.recoverPendingOperations() == [
                RecoveryReport(journal: journalFile, outcome: changed ? .rolledBack : .completed),
            ])
            if changed {
                try expectRolledBack(sandbox, folder: folder, content: expected)
            } else {
                let package = VaultPackage(protecting: folder)
                let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted()
                #expect(names == ["Tax 2026.latchfold", "journal"])
                try engine.unlock(package: package, folderKey: vault.folderKey)
                #expect(try contents(of: folder) == original)
                try engine.relock(package: package)
            }
        }
    }

    /// Absturz mitten im Löschen des Originals. Der halb gelöschte Ordner sieht aus wie ein
    /// veränderter, darf die Kopie aber nicht mehr kosten: es wird zu Ende gelöscht.
    @Test func crashWhileDeletingTheOriginalStillCompletes() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let plan = try crashedLock(sandbox, folder: folder, at: .published)
            let journalFile = sandbox.journal.file(for: plan.entry)

            var entry = try sandbox.journal.read(journalFile)
            #expect(entry.phase == .committed)
            try FileManager.default.moveItem(at: folder, to: entry.retiredSourceURL)
            entry.phase = .discarding
            try sandbox.journal.write(entry)
            try FileManager.default.removeItem(at: entry.retiredSourceURL.appendingPathComponent("sub"))

            let engine = sandbox.engine()
            #expect(try engine.recoverPendingOperations() == [RecoveryReport(journal: journalFile, outcome: .completed)])
            let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted()
            #expect(names == ["Tax 2026.latchfold", "journal"])
            let package = VaultPackage(protecting: folder)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: folder) == original)
            try engine.relock(package: package)
        }
    }

    /// Der Vermerk "wird gelöscht" steht im Journal, bevor die erste Datei verschwindet.
    @Test func deletionIsRecordedBeforeItStarts() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let plan = try crashedLock(sandbox, folder: folder, at: .sourceRemoved)
            let entry = try sandbox.journal.read(sandbox.journal.file(for: plan.entry))
            #expect(entry.phase == .discarding)
            #expect(entry.sourceFingerprint != nil)
            #expect(!exists(folder) && !exists(entry.retiredSourceURL))
        }
    }

    /// Das veränderte Original soll an seinen Ort zurück, aber dort liegt inzwischen etwas
    /// anderes. Dann bleibt alles stehen: Original, Kopie und Journal. Ist der Ort wieder frei,
    /// nimmt der nächste Start den Vorgang zurück.
    @Test func occupiedPlaceKeepsEverythingUntilItIsFree() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let plan = try crashedLock(sandbox, folder: folder, at: .published)
            let journalFile = sandbox.journal.file(for: plan.entry)
            let retired = plan.entry.retiredSourceURL
            try FileManager.default.moveItem(at: folder, to: retired)
            try SourceChange.newFile.apply(to: retired)
            let changed = try contents(of: retired)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("someone else".utf8).write(to: folder.appendingPathComponent("other.txt"))

            let reports = try sandbox.engine().recoverPendingOperations()
            guard case .failed = reports.first?.outcome, reports.count == 1 else {
                Issue.record("expected one failure, got \(reports)")
                return
            }
            #expect(try contents(of: retired) == changed)
            #expect(VaultPackage(protecting: folder).isComplete)
            #expect(exists(folder.appendingPathComponent("other.txt")))
            #expect(exists(journalFile))

            try FileManager.default.removeItem(at: folder)
            #expect(try sandbox.engine().recoverPendingOperations() == [
                RecoveryReport(journal: journalFile, outcome: .rolledBack),
            ])
            try expectRolledBack(sandbox, folder: folder, content: changed)
        }
    }

    /// Nach dem Absturz liegt am Ort des Originals kein gewöhnlicher Ordner mehr: er ist weg,
    /// oder dort steht ein Link auf einen fremden Ordner. Dann gibt es nichts zu löschen. Das
    /// Paket ist die einzige Kopie und bleibt, der fremde Ordner und der Link bleiben auch.
    @Test(arguments: [false, true])
    func originalThatIsNoLongerAFolderIsLeftAlone(replacedByLink: Bool) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let victim = try sandbox.makeFolder("Victim")
            let victimBefore = try contents(of: victim)
            let plan = try crashedLock(sandbox, folder: folder, at: .committed)
            let journalFile = sandbox.journal.file(for: plan.entry)
            try FileManager.default.removeItem(at: folder)
            if replacedByLink {
                try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: victim)
            }

            let engine = sandbox.engine()
            #expect(try engine.recoverPendingOperations() == [RecoveryReport(journal: journalFile, outcome: .completed)])
            #expect(try contents(of: victim) == victimBefore)
            let package = VaultPackage(protecting: folder)
            #expect(package.isComplete && !exists(plan.entry.retiredSourceURL))
            if replacedByLink {
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: folder.path) == victim.path)
                try FileManager.default.removeItem(at: folder)
            }
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: folder) == original)
            try engine.relock(package: package)
        }
    }
}
