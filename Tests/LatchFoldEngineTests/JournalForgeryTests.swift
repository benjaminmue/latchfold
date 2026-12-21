import Foundation
import LatchFoldCore
import LatchFoldTestSupport
import Testing
@testable import LatchFoldEngine

/// Wie ein Journal in den Ordner kommt, ohne dass LatchFold es geschrieben hat.
enum Forgery: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Der blosse Eintrag als JSON: das Format vor der Authentifizierung.
    case withoutCode
    /// Richtig aufgebaut, aber mit einem Schlüssel, den der Fälscher sich selbst gemacht hat.
    case foreignKey

    var testDescription: String { rawValue }

    func plant(_ entry: JournalEntry, in sandbox: Sandbox) throws -> URL {
        let file = sandbox.journal.file(for: entry)
        switch self {
        case .withoutCode:
            try FileManager.default.createDirectory(at: sandbox.journalDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: file)
        case .foreignKey:
            let forger = VaultJournal(
                directory: sandbox.journalDirectory, keys: InMemoryStore(Data(repeating: 3, count: VaultJournal.keyLength))
            )
            try forger.write(entry)
        }
        return file
    }
}

/// Das Journal liegt in einem Ordner, in den jedes Programm des Benutzers schreiben kann.
/// Diese Tests legen gefälschte, veränderte und wieder eingespielte Journale hin und stellen
/// Ordner an die Pfade, die ein echtes Journal nennt. In jedem Fall darf die Wiederherstellung
/// nichts löschen.
@Suite(.serialized) struct JournalForgeryTests {
    private func refused(_ file: URL, _ error: VaultError) -> [RecoveryReport] {
        [RecoveryReport(journal: file, outcome: .failed(String(describing: error)))]
    }

    /// Ordner mit Inhalt an einem Pfad, den ein Journal als Ort seiner Kopie nennt.
    private func plantDirectory(at url: URL) throws -> TreeManifest {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("inner"), withIntermediateDirectories: true)
        try Data("not a copy made by LatchFold".utf8).write(to: url.appendingPathComponent("inner/keep.txt"))
        return try contents(of: url)
    }

    private func lockedFolder(_ sandbox: Sandbox) throws -> (package: VaultPackage, vault: NewVault, original: TreeManifest) {
        let folder = try sandbox.makeFolder()
        let original = try contents(of: folder)
        let vault = try TestVault.shared.get()
        let package = try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
        return (package, vault, original)
    }

    /// Das Paket ist unversehrt: es lässt sich öffnen und enthält, was gesperrt wurde.
    private func expectIntact(
        _ sandbox: Sandbox, _ package: VaultPackage, vault: NewVault, original: TreeManifest
    ) throws {
        let engine = sandbox.engine()
        try? engine.removeLeftoverDirectory(package.folder)
        try engine.unlock(package: package, folderKey: vault.folderKey)
        #expect(try contents(of: package.folder) == original)
        try engine.relock(package: package)
    }

    // MARK: - Gefälschte Journale

    /// Ein gefälschtes Journal "vorbereitet" nennt einen Ordner als verwerfbare Kopie. Er
    /// bleibt, auch wenn der Fälscher ihm die Marke seines Journals gegeben hat, und ob es
    /// auf diesem Mac schon einen Schlüssel für Journale gibt oder nicht.
    @Test(arguments: Forgery.allCases, VaultOperation.allCases)
    func forgedPreparedJournalDeletesNothing(forgery: Forgery, operation: VaultOperation) throws {
        for keyExists in [false, true] {
            try withSandbox { sandbox in
                if keyExists {
                    let own = JournalEntry(operation: .lock, package: VaultPackage(protecting: sandbox.url("Other")))
                    try sandbox.journal.write(own)
                    try sandbox.journal.remove(own)
                }
                let entry = JournalEntry(operation: operation, package: VaultPackage(protecting: sandbox.url("Tax 2026")))
                let before = try plantDirectory(at: entry.stagingURL)
                try OperationMarker.set(entry.marker, on: entry.stagingURL)
                let file = try forgery.plant(entry, in: sandbox)

                #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .journalUnauthenticated(file.path)))
                #expect(try contents(of: entry.stagingURL) == before)
                #expect(exists(file))
            }
        }
    }

    /// Ein gefälschtes Journal "geprüft" behauptet, der Schutz eines Ordners sei schon
    /// aufgehoben, und am Ort des Ordners steht der leere Ordner, der nach einem Neustart vom
    /// letzten Entsperren übrig ist. Das Paket mit dem einzigen Exemplar der Daten bleibt.
    @Test(arguments: Forgery.allCases)
    func forgedCommittedJournalDoesNotDeleteTheVault(forgery: Forgery) throws {
        try withSandbox { sandbox in
            let (package, vault, original) = try lockedFolder(sandbox)
            try FileManager.default.createDirectory(at: package.folder, withIntermediateDirectories: false)
            for phase in [JournalEntry.Phase.committed, .discarding] {
                let entry = JournalEntry(operation: .removeProtection, package: package, phase: phase)
                try OperationMarker.set(entry.marker, on: package.folder)
                let file = try forgery.plant(entry, in: sandbox)

                #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .journalUnauthenticated(file.path)))
                #expect(package.isComplete && exists(file))
                try FileManager.default.removeItem(at: file)
            }
            try expectIntact(sandbox, package, vault: vault, original: original)
        }
    }

    /// Ein gefälschtes Journal "geprüft" behauptet, ein Ordner sei schon gesperrt, und daneben
    /// liegt ein echtes Paket gleichen Namens. Der Ordner bleibt.
    @Test(arguments: Forgery.allCases)
    func forgedCommittedJournalDoesNotDeleteAFolder(forgery: Forgery) throws {
        try withSandbox { sandbox in
            let (package, _, _) = try lockedFolder(sandbox)
            let before = try plantDirectory(at: package.folder)
            for phase in [JournalEntry.Phase.committed, .discarding] {
                let entry = JournalEntry(
                    operation: .lock, package: package, phase: phase,
                    sourceFingerprint: try TreeFingerprint.scan(package.folder)
                )
                try OperationMarker.set(entry.marker, on: package.url)
                let file = try forgery.plant(entry, in: sandbox)

                #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .journalUnauthenticated(file.path)))
                #expect(try contents(of: package.folder) == before)
                #expect(package.isComplete && exists(file) && !exists(entry.retiredSourceURL))
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    // MARK: - Veränderte und wieder eingespielte Journale

    /// Ein echtes Journal eines unterbrochenen Sperrens, an dem ein Byte des Prüfwerts oder des
    /// Eintrags geändert wurde. Solange es so dasteht, wird nichts angefasst: weder die halbe
    /// Kopie noch das Original. Mit den ursprünglichen Bytes wird normal aufgeräumt.
    @Test(arguments: ["mac", "entry"], [VaultStep.contentCopied, .committed])
    func tamperedCodeOfAGenuineJournalDeletesNothing(field: String, step: VaultStep) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let plan = try engine.prepareLock(of: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(throws: Interrupted(step: step)) {
                try engine.runLock(
                    plan, header: vault.header, folderKey: vault.folderKey, progress: StepRecorder(failingAt: step).handle
                )
            }
            let file = sandbox.journal.file(for: plan.entry)
            let genuine = try Data(contentsOf: file)

            var json = try #require(try JSONSerialization.jsonObject(with: genuine) as? [String: Any])
            let encoded = try #require(json[field] as? String)
            var bytes = try #require(Data(base64Encoded: encoded))
            bytes[bytes.count - 1] ^= 0x80
            json[field] = bytes.base64EncodedString()
            try JSONSerialization.data(withJSONObject: json).write(to: file)

            #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .journalUnauthenticated(file.path)))
            #expect(try contents(of: folder) == original)
            #expect(exists(plan.entry.stagingURL) && exists(file))
            #expect(OperationMarker.isSet(plan.entry.marker, on: plan.entry.stagingURL))
            #expect(!exists(plan.entry.destinationURL))

            try genuine.write(to: file)
            let outcome: RecoveryOutcome = step == .committed ? .completed : .rolledBack
            #expect(try sandbox.engine().recoverPendingOperations() == [RecoveryReport(journal: file, outcome: outcome)])
            #expect(!exists(plan.entry.stagingURL) && !exists(file))
        }
    }

    /// Ein echtes Journal, aufgehoben und nach dem Ende des Vorgangs wieder hingelegt. Die
    /// Marke des Vorgangs ist dann weg, also gilt das Paket nicht mehr als seine Kopie: ein
    /// Ordner, der inzwischen am alten Ort steht, bleibt.
    @Test func replayedJournalOfAFinishedLockDeletesNothing() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            let vault = try TestVault.shared.get()
            let plan = try engine.prepareLock(of: folder, header: vault.header, folderKey: vault.folderKey)
            let file = sandbox.journal.file(for: plan.entry)
            var kept: Data?
            try engine.finishing(plan.entry) {
                try engine.runLock(plan, header: vault.header, folderKey: vault.folderKey) { step in
                    if step == .committed { kept = try Data(contentsOf: file) }
                }
            }
            #expect(!exists(file) && !exists(folder))

            let before = try plantDirectory(at: folder)
            try #require(kept).write(to: file)
            #expect(try sandbox.journal.read(file).phase == .committed)
            #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .journalInconsistent(file.path)))
            #expect(try contents(of: folder) == before)
            #expect(VaultPackage(protecting: folder).isComplete)
        }
    }

    // MARK: - Ordner ohne die Marke des Vorgangs

    /// Ein echtes Journal "vorbereitet", aber am Ort der Kopie liegt ein Ordner, den dieser
    /// Vorgang nicht angelegt hat: ohne Marke, mit der Marke eines anderen Vorgangs, oder ein
    /// Link auf einen markierten Ordner. Er wird nicht gelöscht.
    @Test(arguments: VaultOperation.allCases, ["none", "other", "link"])
    func stagingWithoutTheMarkerIsKept(operation: VaultOperation, marker: String) throws {
        try withSandbox { sandbox in
            let entry = JournalEntry(operation: operation, package: VaultPackage(protecting: sandbox.url("Tax 2026")))
            try sandbox.journal.write(entry)
            let file = sandbox.journal.file(for: entry)

            var kept = entry.stagingURL
            switch marker {
            case "other":
                _ = try plantDirectory(at: kept)
                try OperationMarker.set(UUID(), on: kept)
            case "link":
                kept = sandbox.url("elsewhere")
                _ = try plantDirectory(at: kept)
                try OperationMarker.set(entry.marker, on: kept)
                try FileManager.default.createSymbolicLink(at: entry.stagingURL, withDestinationURL: kept)
            default:
                _ = try plantDirectory(at: kept)
            }
            let before = try contents(of: kept)

            #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .mountpointOccupied(entry.staging)))
            #expect(try contents(of: kept) == before)
            #expect(exists(file))
            if marker == "link" {
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: entry.staging) == kept.path)
            }
        }
    }

    /// Stürzt LatchFold ab, bevor der frisch angelegte Ordner seine Marke hat, bleibt ein leerer
    /// Ordner. Den zu entfernen kostet nichts, und der Vorgang gilt als zurückgenommen.
    @Test(arguments: VaultOperation.allCases)
    func emptyStagingWithoutTheMarkerIsRemoved(operation: VaultOperation) throws {
        try withSandbox { sandbox in
            let entry = JournalEntry(operation: operation, package: VaultPackage(protecting: sandbox.url("Tax 2026")))
            try sandbox.journal.write(entry)
            try FileManager.default.createDirectory(at: entry.stagingURL, withIntermediateDirectories: false)

            #expect(try sandbox.engine().recoverPendingOperations() == [
                RecoveryReport(journal: sandbox.journal.file(for: entry), outcome: .rolledBack),
            ])
            #expect(!exists(entry.stagingURL))
            try #expect(sandbox.journal.pendingFiles().isEmpty)
        }
    }

    /// Ein echtes Journal "geprüft", aber die Kopie am Ort der Kopie trägt die Marke nicht. Sie
    /// wird nicht veröffentlicht, und das Original bleibt.
    @Test func committedJournalWithUnmarkedStagingKeepsEverything() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let entry = JournalEntry(
                operation: .lock, package: VaultPackage(protecting: folder),
                phase: .committed, sourceFingerprint: try TreeFingerprint.scan(folder)
            )
            try sandbox.journal.write(entry)
            let file = sandbox.journal.file(for: entry)
            let staged = VaultPackage(directory: entry.stagingURL)
            try FileManager.default.createDirectory(at: staged.image, withIntermediateDirectories: true)
            try staged.writeHeader(TestVault.shared.get().header)

            #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .journalInconsistent(file.path)))
            #expect(try contents(of: folder) == original)
            #expect(staged.isComplete && !exists(entry.destinationURL) && exists(file))
        }
    }

    /// Ein echtes Journal "geprüft" zum Aufheben des Schutzes, aber der Ordner am Ziel ist nicht
    /// die Kopie dieses Vorgangs: ohne Marke, mit einer anderen, oder ein Link auf einen
    /// markierten Ordner. Das Paket wird nicht gelöscht. Erst mit der richtigen Marke am Ziel
    /// stellt die Wiederherstellung fertig.
    @Test(arguments: [JournalEntry.Phase.committed, .discarding])
    func destinationWithoutTheMarkerKeepsTheVault(phase: JournalEntry.Phase) throws {
        try withSandbox { sandbox in
            let (package, vault, original) = try lockedFolder(sandbox)
            let entry = JournalEntry(operation: .removeProtection, package: package, phase: phase)
            try sandbox.journal.write(entry)
            let file = sandbox.journal.file(for: entry)
            let inconsistent = refused(file, .journalInconsistent(file.path))
            let files = FileManager.default

            // Der leere Ordner, der nach einem Neustart vom letzten Entsperren übrig ist.
            try files.createDirectory(at: package.folder, withIntermediateDirectories: false)
            #expect(try sandbox.engine().recoverPendingOperations() == inconsistent)
            try OperationMarker.set(UUID(), on: package.folder)
            #expect(try sandbox.engine().recoverPendingOperations() == inconsistent)

            try files.removeItem(at: package.folder)
            let elsewhere = sandbox.url("elsewhere")
            try files.createDirectory(at: elsewhere, withIntermediateDirectories: false)
            try OperationMarker.set(entry.marker, on: elsewhere)
            try files.createSymbolicLink(at: package.folder, withDestinationURL: elsewhere)
            #expect(try sandbox.engine().recoverPendingOperations() == inconsistent)

            try files.removeItem(at: package.folder)
            #expect(try sandbox.engine().recoverPendingOperations() == inconsistent)
            #expect(package.isComplete && exists(file))
            try expectIntact(sandbox, package, vault: vault, original: original)

            // Gegenprobe: liegt am Ziel der Ordner mit der Marke dieses Vorgangs, zählt er als
            // die geprüfte Kopie, und das Paket verschwindet.
            try files.createDirectory(at: package.folder, withIntermediateDirectories: false)
            try OperationMarker.set(entry.marker, on: package.folder)
            #expect(try sandbox.engine().recoverPendingOperations() == [RecoveryReport(journal: file, outcome: .completed)])
            #expect(!exists(package.url) && !exists(file))
            #expect(!OperationMarker.isSet(entry.marker, on: package.folder))
        }
    }

    /// Ein echtes Journal "geprüft" zum Sperren, aber am Ziel liegt ein Paket, das nicht die
    /// Kopie dieses Vorgangs ist: ein echtes, vollständiges Paket ohne Marke oder mit einer
    /// anderen. Der Ordner bleibt.
    @Test(arguments: [JournalEntry.Phase.committed, .discarding])
    func destinationPackageWithoutTheMarkerKeepsTheFolder(phase: JournalEntry.Phase) throws {
        try withSandbox { sandbox in
            let (package, _, _) = try lockedFolder(sandbox)
            let before = try plantDirectory(at: package.folder)
            let entry = JournalEntry(
                operation: .lock, package: package, phase: phase,
                sourceFingerprint: try TreeFingerprint.scan(package.folder)
            )
            try sandbox.journal.write(entry)
            let file = sandbox.journal.file(for: entry)
            if phase == .discarding {
                try FileManager.default.moveItem(at: package.folder, to: entry.retiredSourceURL)
            }
            let kept = phase == .discarding ? entry.retiredSourceURL : package.folder

            #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .journalInconsistent(file.path)))
            try OperationMarker.set(UUID(), on: package.url)
            #expect(try sandbox.engine().recoverPendingOperations() == refused(file, .journalInconsistent(file.path)))
            #expect(try contents(of: kept) == before)
            #expect(package.isComplete && exists(file))
        }
    }

    /// Nach einem gelungenen Vorgang trägt nichts mehr eine Marke.
    @Test func noMarkerIsLeftAfterAnOperation() throws {
        try withSandbox { sandbox in
            let (package, vault, _) = try lockedFolder(sandbox)
            #expect(getxattr(package.url.path, OperationMarker.attributeName, nil, 0, 0, XATTR_NOFOLLOW) == -1)
            let folder = try sandbox.engine().removeProtection(package: package, folderKey: vault.folderKey)
            #expect(getxattr(folder.path, OperationMarker.attributeName, nil, 0, 0, XATTR_NOFOLLOW) == -1)
        }
    }
}
