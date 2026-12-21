import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldEngine

private let denyDelete = "everyone deny delete"
private let denyDeleteChild = "everyone deny delete_child"

/// Ein Schutz, den der Benutzer auf den Ordner oder etwas darin gelegt hat, und was die
/// Prüfung dazu meldet.
struct Protection: Sendable, CustomTestStringConvertible {
    typealias Change = @Sendable (URL) throws -> Void

    let testDescription: String
    /// Wo der Ordner unter dem Ordner des Tests liegt.
    var location = "Tax 2026"
    /// Legt den Schutz an. Bekommt den Ordner, der gesperrt werden soll.
    let apply: Change
    let relativePath: String
    let obstacle: RemovalObstacle

    /// `path` relativ zum Ordner, leer für den Ordner selbst, `..` für den Ordner darüber.
    private static func target(_ path: String, in folder: URL) -> URL {
        path.isEmpty ? folder : URL(fileURLWithPath: folder.path + "/" + path).standardizedFileURL
    }

    static func flag(_ flags: Int32, on path: String) -> Change {
        { #expect(lchflags(target(path, in: $0).path, UInt32(flags)) == 0, "\(path)") }
    }

    static func list(_ rule: String, on path: String) -> Change {
        { try AccessList.add(rule, to: target(path, in: $0)) }
    }

    static func mode(_ mode: mode_t, on path: String) -> Change {
        { #expect(chmod(target(path, in: $0).path, mode) == 0, "\(path)") }
    }

    /// Die vier gemessenen Fälle, in denen ein Sperren bisher halb fertig endete.
    static let measured = [
        Protection(
            testDescription: "the folder denies delete", apply: list(denyDelete, on: ""),
            relativePath: ".", obstacle: .protected
        ),
        Protection(
            testDescription: "the folder is uchg", apply: flag(UF_IMMUTABLE, on: ""), relativePath: ".", obstacle: .locked
        ),
        Protection(
            testDescription: "a file is uchg", apply: flag(UF_IMMUTABLE, on: "sub/b.bin"),
            relativePath: "sub/b.bin", obstacle: .locked
        ),
        Protection(
            testDescription: "a subfolder with content is 0555", apply: mode(0o555, on: "sub"),
            relativePath: "sub", obstacle: .readOnly
        ),
    ]

    /// Ihre Verwandten: dieselben Ursachen an anderer Stelle und in anderer Form.
    static let related = [
        Protection(
            testDescription: "the folder is uappnd", apply: flag(UF_APPEND, on: ""), relativePath: ".", obstacle: .locked
        ),
        Protection(
            testDescription: "a file is uappnd", apply: flag(UF_APPEND, on: "a.txt"), relativePath: "a.txt", obstacle: .locked
        ),
        Protection(
            testDescription: "a subfolder with content is uchg", apply: flag(UF_IMMUTABLE, on: "sub"),
            relativePath: "sub", obstacle: .locked
        ),
        Protection(
            testDescription: "a subfolder is uappnd", apply: flag(UF_APPEND, on: "sub/deep"),
            relativePath: "sub/deep", obstacle: .locked
        ),
        Protection(
            testDescription: "a symbolic link is uchg", apply: flag(UF_IMMUTABLE, on: "link"),
            relativePath: "link", obstacle: .locked
        ),
        Protection(
            testDescription: "a subfolder with content is 0500", apply: mode(0o500, on: "sub/deep"),
            relativePath: "sub/deep", obstacle: .readOnly
        ),
        Protection(
            testDescription: "a subfolder denies delete_child", apply: list(denyDeleteChild, on: "sub/deep"),
            relativePath: "sub/deep", obstacle: .protected
        ),
        Protection(
            testDescription: "a file below denies delete", apply: list(denyDelete, on: "sub/deep/c.txt"),
            relativePath: "sub/deep/c.txt", obstacle: .protected
        ),
        Protection(
            testDescription: "a file at the top denies delete", apply: list(denyDelete, on: "a.txt"),
            relativePath: "a.txt", obstacle: .protected
        ),
        Protection(
            testDescription: "an empty subfolder denies delete", apply: list(denyDelete, on: "empty"),
            relativePath: "empty", obstacle: .protected
        ),
        Protection(
            testDescription: "a file denies delete in a folder that is 0555",
            apply: { try list(denyDelete, on: "leer.txt")($0); try mode(0o555, on: "")($0) },
            relativePath: "leer.txt", obstacle: .protected
        ),
        Protection(
            testDescription: "the folder above is 0555", location: "parent/Tax 2026", apply: mode(0o555, on: ".."),
            relativePath: ".", obstacle: .protected
        ),
        Protection(
            testDescription: "the folder above denies delete_child", location: "parent/Tax 2026",
            apply: list(denyDeleteChild, on: ".."), relativePath: ".", obstacle: .protected
        ),
        Protection(
            testDescription: "the folder above is uchg", location: "parent/Tax 2026", apply: flag(UF_IMMUTABLE, on: ".."),
            relativePath: ".", obstacle: .protected
        ),
    ]
}

extension Sandbox {
    /// Der Ordner aus `makeFolder` an einem Ort unter dem Ordner des Tests.
    func makeFolder(at location: String) throws -> URL {
        let folder = url(location)
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        let made = try makeFolder("made")
        try FileManager.default.moveItem(at: made, to: folder)
        return folder
    }
}

/// Ein Ordner, den macOS nachher nicht löschen liesse, wird abgelehnt, bevor etwas entsteht.
@Suite struct UnremovableFolderTests {
    /// Nichts ist entstanden und nichts verändert: kein Paket, keine Kopie, kein Journal, der
    /// Ordner mit allem, was er und seine Einträge tragen, wie vorher.
    private func expectUntouched(_ sandbox: Sandbox, folder: URL, state: TreeFingerprint) throws {
        let neighbours = try FileManager.default.contentsOfDirectory(atPath: folder.deletingLastPathComponent().path)
        #expect(neighbours.filter { $0 != "journal" } == [folder.lastPathComponent])
        try #expect(sandbox.journal.pendingFiles().isEmpty)
        #expect(try TreeFingerprint.scan(folder) == state)
        #expect(!MountTable.isMountpoint(folder))
    }

    @Test(arguments: Protection.measured + Protection.related)
    func protectedFolderIsRefusedBeforeAnythingExists(_ protection: Protection) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder(at: protection.location)
            try protection.apply(folder)
            let state = try TreeFingerprint.scan(folder)
            let content = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let steps = StepRecorder()
            #expect(throws: VaultError.cannotRemoveOriginal(relativePath: protection.relativePath, reason: protection.obstacle)) {
                try sandbox.engine().lock(
                    folder: folder, header: vault.header, folderKey: vault.folderKey, progress: steps.handle
                )
            }
            #expect(steps.steps.isEmpty)
            try expectUntouched(sandbox, folder: folder, state: state)
            #expect(try contents(of: folder) == content)
        }
    }

    /// Das Sticky-Bit: in einem solchen Ordner löscht nur, wem der Eintrag oder der Ordner
    /// gehört. Ein Eintrag eines fremden Besitzers lässt sich ohne root nicht anlegen, deshalb
    /// fragt die Prüfung hier für einen anderen Benutzer, dem nichts davon gehört.
    @Test(arguments: [("sub", "sub/b.bin"), ("", ".hidden"), ("..", ".")])
    func entryOfAnotherOwnerInAStickyFolderIsRefused(sticky: String, expected: String) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder(at: "parent/Tax 2026")
            try Protection.mode(0o1777, on: sticky)(folder)
            let state = try TreeFingerprint.scan(folder)
            let vault = try TestVault.shared.get()
            let engine = sandbox.engine()
            #expect(throws: VaultError.cannotRemoveOriginal(relativePath: expected, reason: .protected)) {
                try engine.prepareLock(
                    of: folder, header: vault.header, folderKey: vault.folderKey, removal: RemovalCheck(user: getuid() + 1)
                )
            }
            try expectUntouched(sandbox, folder: folder, state: state)

            // Dem Besitzer und root steht das Sticky-Bit nicht im Weg.
            let entries = try TreeManifest.scan(folder, hashing: false).entries.keys
            #expect(try RemovalCheck().firstObstacle(in: folder, entries: entries) == nil)
            #expect(try RemovalCheck(user: 0).firstObstacle(in: folder, entries: entries) == nil)
        }
    }

    /// Rechte und Zugriffsliste des Ordners selbst setzt LatchFold vor dem Löschen zurück. Das
    /// kann nur sein Besitzer. Für jeden anderen ist ein solcher Ordner ein Hindernis.
    @Test(arguments: [(mode_t(0o555), [String](), RemovalObstacle.readOnly), (0o755, [denyDeleteChild], .protected)])
    func restrictionsOfTheFolderItselfCountOnlyForAnotherOwner(
        mode: mode_t, rules: [String], obstacle: RemovalObstacle
    ) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            for rule in rules {
                try AccessList.add(rule, to: folder)
            }
            #expect(chmod(folder.path, mode) == 0)
            let entries = try TreeManifest.scan(folder, hashing: false).entries.keys
            #expect(try RemovalCheck().firstObstacle(in: folder, entries: entries) == nil)
            #expect(try RemovalCheck(user: getuid() + 1).firstObstacle(in: folder, entries: entries)
                == RemovalCheck.Finding(relativePath: ".", obstacle: obstacle))
        }
    }

    /// Was sich löschen lässt, wird gesperrt, auch wenn es geschützt aussieht: ein leerer
    /// Ordner ohne Schreibrecht, eine Datei ohne Schreibrecht, ein Link auf eine geschützte
    /// Datei ausserhalb, und eine Datei, deren Liste das Löschen eigens erlaubt.
    @Test func whatLooksProtectedButCanBeRemovedIsLocked() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let outside = sandbox.url("outside.txt")
            try Data("x".utf8).write(to: outside)
            try FileManager.default.createSymbolicLink(
                at: folder.appendingPathComponent("sub/outside"), withDestinationURL: outside
            )
            try Protection.flag(UF_IMMUTABLE, on: "../outside.txt")(folder)
            try Protection.mode(0o555, on: "empty")(folder)
            try Protection.mode(0o444, on: "a.txt")(folder)
            try Protection.list("everyone allow delete", on: "sub/deep/c.txt")(folder)
            try Protection.mode(0o555, on: "sub/deep")(folder)
            let content = try contents(of: folder)

            let vault = try TestVault.shared.get()
            let engine = sandbox.engine()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted()
                == ["Tax 2026.latchfold", "journal", "outside.txt"])
            try #expect(sandbox.journal.pendingFiles().isEmpty)
            try engine.removeProtection(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: folder) == content)
        }
    }

    /// Verschwindet ein Eintrag zwischen dem Lesen des Inhalts und der Prüfung, scheitert das
    /// Sperren, statt den Eintrag zu übergehen.
    @Test func entryThatCannotBeReadIsAnError() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            #expect(throws: (any Error).self) {
                try RemovalCheck().firstObstacle(in: folder, entries: ["a.txt", "missing"])
            }
            #expect(throws: (any Error).self) {
                try RemovalCheck().firstObstacle(in: sandbox.url("missing"), entries: [String]())
            }
        }
    }

    @Test func onlyAnEntryThatDeniesDeleteCounts() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let file = folder.appendingPathComponent("a.txt")
            #expect(!AccessControlList.deniesDelete(at: file.path))
            #expect(!AccessControlList.deniesDelete(at: sandbox.url("missing").path))
            try AccessList.add("everyone allow delete", to: file)
            try AccessList.add("everyone deny write,append", to: file)
            #expect(!AccessControlList.deniesDelete(at: file.path))
            try AccessList.add("everyone deny writeattr,delete", to: file)
            #expect(AccessControlList.deniesDelete(at: file.path))
            // Der Link selbst trägt keine Liste, auch wenn sein Ziel eine hat.
            #expect(!AccessControlList.deniesDelete(at: folder.appendingPathComponent("link").path))
        }
    }
}

/// Scheitert das Löschen des Originals trotz der Prüfung, bleibt der Zustand sicher und
/// lässt sich abschliessen.
@Suite(.serialized) struct OriginalRemainsTests {
    /// Sperrt einen Ordner, dessen Original sich im letzten Augenblick nicht mehr löschen
    /// lässt: nach der letzten Prüfung verbietet der Ordner darüber, Einträge zu entfernen.
    /// Die Frage nach offenen Dateien ist die Stelle unmittelbar vor dem Löschen.
    private func lockLeavingARemainder(_ sandbox: Sandbox) throws -> (folder: URL, remainder: URL, journal: URL) {
        let folder = try sandbox.makeFolder(at: "parent/Tax 2026")
        let parent = folder.deletingLastPathComponent()
        let remainder = parent.appendingPathComponent(".Tax 2026.latchfold-original")
        let engine = sandbox.engine(openFiles: { url in
            if url.path == remainder.path {
                try? AccessList.add(denyDeleteChild, to: parent)
            }
            return OpenFilesReport(processNames: [])
        })
        let vault = try TestVault.shared.get()
        let steps = StepRecorder()
        #expect(throws: VaultError.originalRemains(folder: folder.path, remainder: remainder.path)) {
            try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey, progress: steps.handle)
        }
        #expect(steps.steps.last == .published)
        let journal = try #require(try sandbox.journal.pendingFiles().first)
        #expect(try sandbox.journal.read(journal).phase == .discarding)
        return (folder, remainder, journal)
    }

    /// Das Paket ist vollständig, der Rest liegt am versteckten Namen, das Journal bleibt.
    private func expectRemainder(_ sandbox: Sandbox, _ locked: (folder: URL, remainder: URL, journal: URL)) throws {
        #expect(VaultPackage(protecting: locked.folder).isComplete)
        #expect(exists(locked.remainder) && !exists(locked.folder) && exists(locked.journal))
        #expect(try isHidden(locked.remainder))
    }

    /// Der nächste Start, und jeder weitere, meldet genau das, mit Ordner und Pfad des Rests.
    /// Sobald der Rest weg ist, schliesst ein Start den Vorgang ab: entweder hat ihn der
    /// Benutzer selbst entfernt, oder das Hindernis ist weg und LatchFold löscht ihn.
    @Test(arguments: [true, false])
    func remainderIsReportedAtEveryStartUntilItIsGone(removedByTheUser: Bool) throws {
        try withSandbox { sandbox in
            let original = try contents(of: sandbox.makeFolder("reference"))
            try FileManager.default.removeItem(at: sandbox.url("reference"))
            let locked = try lockLeavingARemainder(sandbox)
            try expectRemainder(sandbox, locked)

            let reported = [RecoveryReport(
                journal: locked.journal,
                outcome: .originalRemains(folder: locked.folder.path, remainder: locked.remainder.path)
            )]
            for _ in 1 ... 2 {
                #expect(try sandbox.engine().recoverPendingOperations() == reported)
                try expectRemainder(sandbox, locked)
            }

            try AccessList.remove(from: locked.folder.deletingLastPathComponent())
            if removedByTheUser {
                try FileManager.default.removeItem(at: locked.remainder)
            }
            #expect(try sandbox.engine().recoverPendingOperations() == [
                RecoveryReport(journal: locked.journal, outcome: .completed),
            ])
            try #expect(sandbox.journal.pendingFiles().isEmpty)
            try #expect(FileManager.default.contentsOfDirectory(atPath: sandbox.journalDirectory.path).isEmpty)
            let parent = locked.folder.deletingLastPathComponent()
            #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == ["Tax 2026.latchfold"])
            #expect(try sandbox.engine().recoverPendingOperations().isEmpty)

            // Die gesperrte Kopie enthält alles, auch wenn vom Original etwas übrig blieb.
            let vault = try TestVault.shared.get()
            try sandbox.engine().removeProtection(package: VaultPackage(protecting: locked.folder), folderKey: vault.folderKey)
            #expect(try contents(of: locked.folder) == original)
        }
    }

    /// Wird der Rest verändert, bevor er weg ist, gilt, was für jedes veränderte Original
    /// gilt: es wird nichts mehr gelöscht.
    @Test func changedRemainderIsNotDeleted() throws {
        try withSandbox { sandbox in
            let locked = try lockLeavingARemainder(sandbox)
            try AccessList.remove(from: locked.folder.deletingLastPathComponent())
            try Data("neu".utf8).write(to: locked.remainder.appendingPathComponent("added.txt"))
            #expect(try sandbox.engine().recoverPendingOperations() == [
                RecoveryReport(journal: locked.journal, outcome: .originalChanged(locked.remainder.path)),
            ])
            #expect(exists(locked.remainder.appendingPathComponent("added.txt")))
            try expectRemainder(sandbox, locked)
        }
    }
}
