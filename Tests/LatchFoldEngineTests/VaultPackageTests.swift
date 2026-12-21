import CryptoKit
import Foundation
import LatchFoldCore
import LatchFoldTestSupport
import Testing
@testable import LatchFoldEngine

@Suite struct VaultPackageTests {
    @Test func namesAndPaths() throws {
        let package = try VaultPackage(url: URL(fileURLWithPath: "/Users/test/Tax 2026.latchfold"))
        #expect(VaultPackage.pathExtension == "latchfold")
        #expect(package.url.path == "/Users/test/Tax 2026.latchfold")
        #expect(package.displayName == "Tax 2026")
        #expect(package.folder.path == "/Users/test/Tax 2026")
        #expect(package.header.path == "/Users/test/Tax 2026.latchfold/header.json")
        #expect(package.image.path == "/Users/test/Tax 2026.latchfold/data.sparsebundle")
    }

    @Test(arguments: ["/Users/test/Tax 2026", "/Users/test/Tax.sparsebundle", "/Users/test/Tax.latchfold.bak"])
    func rejectsOtherExtensions(path: String) {
        #expect(throws: VaultError.notAPackage(path)) { try VaultPackage(url: URL(fileURLWithPath: path)) }
    }

    @Test func packageOfAFolderIsItsNeighbour() throws {
        let package = VaultPackage(protecting: URL(fileURLWithPath: "/Users/test/./Other/../Tax 2026/"))
        #expect(package.url.path == "/Users/test/Tax 2026.latchfold")
        let same = try VaultPackage(url: URL(fileURLWithPath: "/Users/test/Tax 2026.latchfold"))
        #expect(package == same)
    }

    /// Ein Name mit Punkt bleibt ganz erhalten.
    @Test func folderNamesWithDotsSurvive() {
        let package = VaultPackage(protecting: URL(fileURLWithPath: "/Users/test/v1.2 notes"))
        #expect(package.url.lastPathComponent == "v1.2 notes.latchfold")
        #expect(package.displayName == "v1.2 notes")
    }

    @Test func stagingDirectoryKeepsItsName() {
        let staged = VaultPackage(directory: URL(fileURLWithPath: "/Users/test/.Tax.latchfold-locking"))
        #expect(staged.url.lastPathComponent == ".Tax.latchfold-locking")
        #expect(staged.header.lastPathComponent == "header.json")
    }

    @Test func completenessNeedsHeaderAndImage() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Tax.latchfold"))
            #expect(!package.isComplete)
            try FileManager.default.createDirectory(at: package.image, withIntermediateDirectories: true)
            #expect(!package.isComplete)
            try package.writeHeader(TestVault.shared.get().header)
            #expect(package.isComplete)
            try FileManager.default.removeItem(at: package.image)
            #expect(!package.isComplete)
        }
    }

    @Test func writesAndReadsTheHeader() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Tax.latchfold"))
            let header = try TestVault.shared.get().header
            try package.writeHeader(header)
            #expect(try package.readHeader() == header)
            #expect(try Data(contentsOf: package.header) == header.encoded())
            let permissions = try FileManager.default.attributesOfItem(atPath: package.header.path)[.posixPermissions]
            #expect(permissions as? Int == 0o600)
        }
    }

    @Test func missingHeaderMeansNoPackage() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Tax.latchfold"))
            #expect(throws: VaultError.notAPackage(package.url.path)) { try package.readHeader() }
        }
    }

    @Test func damagedHeaderIsReported() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Tax.latchfold"))
            try FileManager.default.createDirectory(at: package.url, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: package.header)
            #expect(throws: VaultHeaderError.malformed) { try package.readHeader() }
        }
    }

    @Test func invalidHeaderIsNotWritten() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Tax.latchfold"))
            let header = try TestVault.shared.get().header
            let data = try #require(String(data: header.encoded(), encoding: .utf8))
            let futureVersion = try JSONDecoder().decode(
                VaultHeader.self, from: Data(data.replacingOccurrences(of: "\"formatVersion\" : 1", with: "\"formatVersion\" : 2").utf8)
            )
            #expect(throws: VaultHeaderError.unsupportedVersion(2)) { try package.writeHeader(futureVersion) }
            #expect(!exists(package.header))
        }
    }

    /// Passwortwechsel nur im Header: das Image und sein Schlüssel bleiben, wie sie sind.
    @Test func updateHeaderChangesThePassword() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Tax.latchfold"))
            let vault = try TestVault.make()
            try package.writeHeader(vault.header)

            try package.updateHeader { header in
                var generator = SystemRandomNumberGenerator()
                let folderKey = try header.unlock(password: TestVault.password, kdf: TestVault.kdf)
                try header.replacePassword("another long password", folderKey: folderKey, kdf: TestVault.kdf, using: &generator)
            }

            let stored = try package.readHeader()
            #expect(try stored.unlock(password: "another long password", kdf: TestVault.kdf) == vault.folderKey)
            #expect(throws: VaultHeaderError.wrongPassword) {
                try stored.unlock(password: TestVault.password, kdf: TestVault.kdf)
            }
        }
    }

    @Test func updateHeaderReturnsTheValueOfTheChange() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Tax.latchfold"))
            let vault = try TestVault.make()
            try package.writeHeader(vault.header)

            let codes = try package.updateHeader { header in
                var generator = SystemRandomNumberGenerator()
                return try header.regenerateRecoveryCodes(
                    folderKey: vault.folderKey, kdf: TestVault.kdf, count: 1, using: &generator
                )
            }
            #expect(codes.count == 1)
            #expect(try package.readHeader().remainingRecoveryCodes == 1)

            // Ein verbrauchter Code verschwindet aus der Datei.
            let folderKey = try package.updateHeader { header in
                try header.unlock(recoveryCode: codes[0].formatted, kdf: TestVault.kdf)
            }
            #expect(folderKey == vault.folderKey)
            #expect(try package.readHeader().remainingRecoveryCodes == 0)
        }
    }

    @Test func failedChangeLeavesTheFileUntouched() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Tax.latchfold"))
            try package.writeHeader(TestVault.shared.get().header)
            let before = try Data(contentsOf: package.header)

            #expect(throws: VaultHeaderError.wrongPassword) {
                try package.updateHeader { header in
                    header.disableTouchID()
                    _ = try header.unlock(password: "wrong horse battery", kdf: TestVault.kdf)
                }
            }
            #expect(try Data(contentsOf: package.header) == before)
        }
    }
}

@Suite struct JournalEntryTests {
    private let package = VaultPackage(protecting: URL(fileURLWithPath: "/Users/test/Tax 2026"))
    private let fingerprint = Data(repeating: 7, count: 32)

    @Test func operationsHaveStableNames() {
        #expect(VaultOperation.allCases.map(\.rawValue) == ["lock", "removeProtection"])
        #expect(JournalEntry.Phase.prepared.rawValue == "prepared")
        #expect(JournalEntry.Phase.committed.rawValue == "committed")
        #expect(JournalEntry.Phase.discarding.rawValue == "discarding")
    }

    @Test func lockMovesTheFolderIntoThePackage() {
        let entry = JournalEntry(operation: .lock, package: package)
        #expect(entry.operation == .lock)
        #expect(entry.phase == .prepared)
        #expect(entry.sourceFingerprint == nil)
        #expect(entry.source == "/Users/test/Tax 2026")
        #expect(entry.destination == "/Users/test/Tax 2026.latchfold")
        #expect(entry.staging == "/Users/test/.Tax 2026.latchfold-locking")
        #expect(entry.mountpoint == "/Users/test/.Tax 2026.latchfold-locking/mount")
        #expect(entry.sourceURL.path == entry.source)
        #expect(entry.destinationURL.path == entry.destination)
        #expect(entry.stagingURL.path == entry.staging)
        #expect(entry.mountpointURL.path == entry.mountpoint)
        // Gelöscht wird am Ende nicht der Ordner an seinem Ort, sondern der zur Seite gerückte.
        #expect(entry.retiredSourceURL.path == "/Users/test/.Tax 2026.latchfold-original")
        #expect(entry.doomedURL == entry.retiredSourceURL)
    }

    @Test func removalMovesThePackageContentBack() {
        let entry = JournalEntry(operation: .removeProtection, package: package, phase: .committed)
        #expect(entry.phase == .committed)
        #expect(entry.source == "/Users/test/Tax 2026.latchfold")
        #expect(entry.destination == "/Users/test/Tax 2026")
        #expect(entry.staging == "/Users/test/.Tax 2026.latchfold-restoring")
        #expect(entry.mountpoint == "/Users/test/Tax 2026.latchfold/mount")
        #expect(entry.doomedURL == entry.sourceURL)
    }

    @Test func everyEntryGetsItsOwnIdentifierAndMarker() {
        let first = JournalEntry(operation: .lock, package: package)
        let second = JournalEntry(operation: .lock, package: package)
        #expect(first.id != second.id)
        #expect(first.marker != second.marker)
        #expect(first.marker != first.id)
        let id = UUID()
        let marker = UUID()
        let given = JournalEntry(id: id, marker: marker, operation: .lock, package: package)
        #expect(given.id == id)
        #expect(given.marker == marker)
    }

    @Test(arguments: VaultOperation.allCases)
    func ownEntriesAreConsistent(operation: VaultOperation) {
        #expect(JournalEntry(operation: operation, package: package).isConsistent)
        for phase in [JournalEntry.Phase.committed, .discarding] {
            #expect(
                JournalEntry(operation: operation, package: package, phase: phase, sourceFingerprint: fingerprint)
                    .isConsistent
            )
        }
    }

    /// Ein geprüftes Sperren ohne den Zustand des Originals dürfte nichts löschen. Das
    /// Entschützen kennt keinen solchen Zustand und braucht ihn nicht.
    @Test(arguments: [JournalEntry.Phase.committed, .discarding])
    func verifiedLockNeedsTheStateOfTheOriginal(phase: JournalEntry.Phase) {
        #expect(!JournalEntry(operation: .lock, package: package, phase: phase).isConsistent)
        #expect(JournalEntry(operation: .removeProtection, package: package, phase: phase).isConsistent)
    }

    private func tampered(_ operation: VaultOperation, _ field: String, _ value: String) throws -> JournalEntry {
        let entry = JournalEntry(operation: operation, package: package)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        json[field] = value
        return try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// Ein Journal, das auf fremde Pfade zeigt, wird nicht ausgeführt.
    @Test(arguments: [
        (VaultOperation.lock, "source", "/Users/test/Documents"),
        (.lock, "staging", "/Users/test/Documents"),
        (.lock, "mountpoint", "/Users/test/Documents"),
        (.lock, "destination", "/Users/test/Documents"),
        (.lock, "destination", "/Users/test/Other.latchfold"),
        (.removeProtection, "source", "/Users/test/Documents"),
        (.removeProtection, "destination", "/Users/test/Documents"),
        (.removeProtection, "staging", "/Users/test/Documents"),
        (.removeProtection, "mountpoint", "/Users/test/Tax 2026"),
        (.lock, "operation", "removeProtection"),
        (.lock, "folderName", "Documents"),
        (.removeProtection, "folderName", "Documents"),
    ])
    func tamperedEntriesAreInconsistent(operation: VaultOperation, field: String, value: String) throws {
        #expect(try !tampered(operation, field, value).isConsistent)
    }

    /// Der vermerkte Name ist der des Ordners, in der Schreibweise auf der Disk. Ohne Angabe
    /// ist es der Name aus dem Pfad.
    @Test(arguments: VaultOperation.allCases)
    func folderNameKeepsItsSpelling(operation: VaultOperation) throws {
        let umlaut = VaultPackage(protecting: URL(fileURLWithPath: "/Users/test/Vertr\u{00E4}ge"))
        let plain = JournalEntry(operation: operation, package: umlaut)
        #expect(hex(plain.folderName) == hex("Vertra\u{0308}ge") && plain.isConsistent)

        let exact = JournalEntry(operation: operation, package: umlaut, folderName: "Vertr\u{00E4}ge")
        #expect(hex(exact.folderName) == hex("Vertr\u{00E4}ge") && exact.isConsistent)
        #expect(hex(exact.destinationName) == hex(operation == .lock ? "Vertr\u{00E4}ge.latchfold" : "Vertr\u{00E4}ge"))
        // Die Bytes überstehen die Ablage.
        let decoded = try JSONDecoder().decode(JournalEntry.self, from: JSONEncoder().encode(exact))
        #expect(hex(decoded.folderName) == hex("Vertr\u{00E4}ge"))

        // Ein anderer Name als der des Ordners ist nicht von LatchFold.
        for foreign in ["Vertrage", "Other", "../Vertr\u{00E4}ge", ""] {
            #expect(!JournalEntry(operation: operation, package: umlaut, folderName: foreign).isConsistent, "\(foreign)")
        }
    }

    @Test func codableRoundTrip() throws {
        let entry = JournalEntry(operation: .removeProtection, package: package, phase: .committed)
        #expect(try JSONDecoder().decode(JournalEntry.self, from: JSONEncoder().encode(entry)) == entry)
        let lock = JournalEntry(operation: .lock, package: package, phase: .discarding, sourceFingerprint: fingerprint)
        #expect(try JSONDecoder().decode(JournalEntry.self, from: JSONEncoder().encode(lock)) == lock)
    }

    /// Im Journal stehen nur Pfade, Kennungen und der Stand, nichts Geheimes.
    @Test func containsOnlyPathsAndState() throws {
        let fields: Set = ["id", "marker", "operation", "source", "destination", "staging", "mountpoint", "folderName", "phase"]
        let encoded = try JSONEncoder().encode(JournalEntry(operation: .lock, package: package))
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(json.keys) == fields)
        let verified = try JSONEncoder().encode(
            JournalEntry(operation: .lock, package: package, phase: .committed, sourceFingerprint: fingerprint)
        )
        let verifiedJSON = try #require(try JSONSerialization.jsonObject(with: verified) as? [String: Any])
        #expect(Set(verifiedJSON.keys) == fields.union(["sourceFingerprint"]))
    }
}

@Suite struct VaultJournalTests {
    private let package = VaultPackage(protecting: URL(fileURLWithPath: "/Users/test/Tax 2026"))

    /// Die Datei eines Journals als veränderbares JSON-Objekt.
    private func envelope(_ file: URL) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    @Test func missingDirectoryMeansNothingPending() throws {
        try withSandbox { sandbox in
            try #expect(sandbox.journal.pendingFiles().isEmpty)
        }
    }

    @Test func writeReadRemove() throws {
        try withSandbox { sandbox in
            let journal = sandbox.journal
            var entry = JournalEntry(operation: .lock, package: package)
            try journal.write(entry)
            let file = journal.file(for: entry)
            #expect(file.lastPathComponent == "\(entry.id.uuidString).json")
            #expect(try journal.pendingFiles().map(\.lastPathComponent) == [file.lastPathComponent])
            #expect(try journal.read(file) == entry)

            entry.phase = .committed
            try journal.write(entry)
            #expect(try journal.read(file).phase == .committed)
            #expect(try journal.pendingFiles().count == 1)

            try journal.remove(entry)
            try #expect(journal.pendingFiles().isEmpty)
            #expect(throws: (any Error).self) { try journal.remove(entry) }
        }
    }

    /// Der Zustand des Originals liegt in einer eigenen Datei neben dem Journal, zählt nicht
    /// als offener Vorgang und verschwindet mit dem Journal. Gelesen wird er nur, wenn er zum
    /// Prüfwert im Journal passt.
    @Test func fingerprintIsStoredNextToTheJournalAndBoundToIt() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let journal = sandbox.journal
            let fingerprint = try TreeFingerprint.scan(folder)
            let entry = try sandbox.verifiedLock(of: VaultPackage(protecting: folder), original: folder)
            try journal.write(entry)
            let file = journal.fingerprintFile(for: entry)
            #expect(file.lastPathComponent == "\(entry.id.uuidString).fingerprint")
            #expect(try Data(contentsOf: file) == fingerprint.encoded)
            #expect(try journal.fingerprint(of: entry) == fingerprint)
            #expect(try journal.pendingFiles() == [journal.file(for: entry)])
            #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)

            // Derselbe Vorgang mit einem anderen Prüfwert, und ein Vorgang ohne Prüfwert.
            var other = entry
            other.sourceFingerprint = Data(repeating: 7, count: 32)
            var without = entry
            without.sourceFingerprint = nil
            for mismatch in [other, without] {
                #expect(throws: VaultError.journalUnauthenticated(file.path)) { try journal.fingerprint(of: mismatch) }
            }
            // Eine Datei mit passendem Prüfwert, aber ohne die feste Form.
            let malformed = Data("not a fingerprint".utf8)
            try malformed.write(to: file)
            other.sourceFingerprint = Data(SHA256.hash(data: malformed))
            #expect(throws: VaultError.journalUnauthenticated(file.path)) { try journal.fingerprint(of: other) }

            try journal.remove(entry)
            #expect(!exists(file))
            #expect(throws: VaultError.journalUnauthenticated(file.path)) { try journal.fingerprint(of: entry) }
        }
    }

    /// Der Schlüssel entsteht beim ersten Schreiben, zufällig und in voller Länge, und bleibt.
    @Test func firstWriteCreatesTheKeyOnce() throws {
        try withSandbox { sandbox in
            #expect(sandbox.journalKeys.current == nil)
            try sandbox.journal.write(JournalEntry(operation: .lock, package: package))
            let key = try #require(sandbox.journalKeys.current)
            #expect(key.count == VaultJournal.keyLength && VaultJournal.keyLength == 32)
            #expect(key != Data(count: 32))
            try sandbox.journal.write(JournalEntry(operation: .removeProtection, package: package))
            #expect(sandbox.journalKeys.writeCount == 1)

            let other = try Sandbox()
            defer { other.cleanUp() }
            try other.journal.write(JournalEntry(operation: .lock, package: package))
            #expect(other.journalKeys.current != key)
        }
    }

    /// Jede Änderung an der Datei macht sie ungültig: am Prüfwert, am Eintrag, an beidem.
    @Test(arguments: ["mac", "entry"])
    func changedFileIsRejected(field: String) throws {
        try withSandbox { sandbox in
            let journal = sandbox.journal
            let entry = JournalEntry(operation: .lock, package: package)
            try journal.write(entry)
            let file = journal.file(for: entry)

            var json = try envelope(file)
            let encoded = try #require(json[field] as? String)
            var bytes = try #require(Data(base64Encoded: encoded))
            bytes[bytes.count / 2] ^= 0x01
            json[field] = bytes.base64EncodedString()
            try JSONSerialization.data(withJSONObject: json).write(to: file)
            #expect(throws: VaultError.journalUnauthenticated(file.path)) { try journal.read(file) }
        }
    }

    /// Ein Eintrag mit neuem Inhalt unter dem Prüfwert eines echten Journals.
    @Test func entrySwappedUnderAGenuineCodeIsRejected() throws {
        try withSandbox { sandbox in
            let journal = sandbox.journal
            let entry = JournalEntry(operation: .lock, package: package)
            try journal.write(entry)
            let file = journal.file(for: entry)
            var json = try envelope(file)
            let forged = JournalEntry(
                id: entry.id, operation: .removeProtection, package: package, phase: .committed
            )
            json["entry"] = try JSONEncoder().encode(forged).base64EncodedString()
            try JSONSerialization.data(withJSONObject: json).write(to: file)
            #expect(throws: VaultError.journalUnauthenticated(file.path)) { try journal.read(file) }
        }
    }

    /// Ohne Prüfwert gilt nichts: ein Journal im Format vor der Authentifizierung, eines mit
    /// leerem Prüfwert, und irgendein anderes JSON.
    @Test func filesWithoutACodeAreRejected() throws {
        try withSandbox { sandbox in
            let journal = sandbox.journal
            let entry = JournalEntry(operation: .lock, package: package)
            try journal.write(entry)
            let file = journal.file(for: entry)
            let plain = try JSONEncoder().encode(entry)
            let emptyCode = try JSONSerialization.data(
                withJSONObject: ["entry": plain.base64EncodedString(), "mac": ""]
            )
            for content in [plain, emptyCode, Data("{}".utf8), Data("not json".utf8), Data()] {
                try content.write(to: file)
                #expect(throws: VaultError.journalUnauthenticated(file.path)) { try journal.read(file) }
            }
        }
    }

    /// Ein Journal, das mit einem anderen Schlüssel geschrieben wurde, und eines, dessen
    /// Schlüssel verloren ging.
    @Test func foreignOrMissingKeyRejectsTheFile() throws {
        try withSandbox { sandbox in
            let entry = JournalEntry(operation: .lock, package: package)
            try sandbox.journal.write(entry)
            let file = sandbox.journal.file(for: entry)

            let foreign = VaultJournal(directory: sandbox.journalDirectory, keys: InMemoryStore(Data(repeating: 9, count: 32)))
            #expect(throws: VaultError.journalUnauthenticated(file.path)) { try foreign.read(file) }
            let keyless = VaultJournal(directory: sandbox.journalDirectory, keys: InMemoryStore())
            #expect(throws: VaultError.journalUnauthenticated(file.path)) { try keyless.read(file) }
            #expect(try sandbox.journal.read(file) == entry)
        }
    }

    /// Ein leerer oder zu kurzer Schlüssel wird nie benutzt: mit ihm liesse sich jeder Prüfwert
    /// nachrechnen. Und ein Fehler der Ablage wird nicht verschluckt.
    @Test func unusableKeyStoresAreErrors() throws {
        try withSandbox { sandbox in
            let entry = JournalEntry(operation: .lock, package: package)
            try sandbox.journal.write(entry)
            let file = sandbox.journal.file(for: entry)
            for length in [0, 16, 33] {
                let weak = VaultJournal(
                    directory: sandbox.journalDirectory, keys: InMemoryStore(Data(repeating: 1, count: length))
                )
                let refused = VaultError.journalUnauthenticated(sandbox.journalDirectory.path)
                #expect(throws: refused, "\(length)") { try weak.read(file) }
                #expect(throws: refused, "\(length)") { try weak.write(entry) }
            }
            #expect(try sandbox.journal.read(file) == entry)

            let unwritable = VaultJournal(directory: sandbox.url("other"), keys: InMemoryStore(failsOnWrite: true))
            #expect(throws: StoreFailure.unavailable) { try unwritable.write(entry) }
            try #expect(unwritable.pendingFiles().isEmpty)
        }
    }

    @Test func listsOnlyJournalFilesInFixedOrder() throws {
        try withSandbox { sandbox in
            let journal = sandbox.journal
            let first = JournalEntry(
                id: try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001")), operation: .lock, package: package
            )
            let second = JournalEntry(
                id: try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002")), operation: .lock, package: package
            )
            try journal.write(second)
            try journal.write(first)
            try Data().write(to: sandbox.journalDirectory.appendingPathComponent("notes.txt"))
            #expect(try journal.pendingFiles().map(\.lastPathComponent) == [
                "00000000-0000-0000-0000-000000000001.json", "00000000-0000-0000-0000-000000000002.json",
            ])
        }
    }

    @Test func missingFileThrows() throws {
        try withSandbox { sandbox in
            #expect(throws: (any Error).self) {
                try sandbox.journal.read(sandbox.journalDirectory.appendingPathComponent("gone.json"))
            }
        }
    }

    @Test func directoryThatIsAFileThrows() throws {
        try withSandbox { sandbox in
            try Data().write(to: sandbox.journalDirectory)
            #expect(throws: (any Error).self) { try sandbox.journal.pendingFiles() }
        }
    }
}
