import Foundation
import LatchFoldCore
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

    @Test func operationsHaveStableNames() {
        #expect(VaultOperation.allCases.map(\.rawValue) == ["lock", "removeProtection"])
        #expect(JournalEntry.Phase.prepared.rawValue == "prepared")
        #expect(JournalEntry.Phase.committed.rawValue == "committed")
    }

    @Test func lockMovesTheFolderIntoThePackage() {
        let entry = JournalEntry(operation: .lock, package: package)
        #expect(entry.operation == .lock)
        #expect(entry.phase == .prepared)
        #expect(entry.source == "/Users/test/Tax 2026")
        #expect(entry.destination == "/Users/test/Tax 2026.latchfold")
        #expect(entry.staging == "/Users/test/.Tax 2026.latchfold-locking")
        #expect(entry.mountpoint == "/Users/test/.Tax 2026.latchfold-locking/mount")
        #expect(entry.sourceURL.path == entry.source)
        #expect(entry.destinationURL.path == entry.destination)
        #expect(entry.stagingURL.path == entry.staging)
        #expect(entry.mountpointURL.path == entry.mountpoint)
    }

    @Test func removalMovesThePackageContentBack() {
        let entry = JournalEntry(operation: .removeProtection, package: package, phase: .committed)
        #expect(entry.phase == .committed)
        #expect(entry.source == "/Users/test/Tax 2026.latchfold")
        #expect(entry.destination == "/Users/test/Tax 2026")
        #expect(entry.staging == "/Users/test/.Tax 2026.latchfold-restoring")
        #expect(entry.mountpoint == "/Users/test/Tax 2026.latchfold/mount")
    }

    @Test func everyEntryGetsItsOwnIdentifier() {
        #expect(JournalEntry(operation: .lock, package: package).id != JournalEntry(operation: .lock, package: package).id)
        let id = UUID()
        #expect(JournalEntry(id: id, operation: .lock, package: package).id == id)
    }

    @Test(arguments: VaultOperation.allCases)
    func ownEntriesAreConsistent(operation: VaultOperation) {
        #expect(JournalEntry(operation: operation, package: package).isConsistent)
        #expect(JournalEntry(operation: operation, package: package, phase: .committed).isConsistent)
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
    ])
    func tamperedEntriesAreInconsistent(operation: VaultOperation, field: String, value: String) throws {
        #expect(try !tampered(operation, field, value).isConsistent)
    }

    @Test func codableRoundTrip() throws {
        let entry = JournalEntry(operation: .removeProtection, package: package, phase: .committed)
        #expect(try JSONDecoder().decode(JournalEntry.self, from: JSONEncoder().encode(entry)) == entry)
    }

    /// Im Journal stehen nur Pfade und der Stand, nichts Geheimes.
    @Test func containsOnlyPathsAndState() throws {
        let encoded = try JSONEncoder().encode(JournalEntry(operation: .lock, package: package))
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(json.keys) == ["id", "operation", "source", "destination", "staging", "mountpoint", "phase"])
    }
}

@Suite struct VaultJournalTests {
    private let package = VaultPackage(protecting: URL(fileURLWithPath: "/Users/test/Tax 2026"))

    @Test func missingDirectoryMeansNothingPending() throws {
        try withSandbox { sandbox in
            try #expect(VaultJournal(directory: sandbox.journalDirectory).pendingFiles().isEmpty)
        }
    }

    @Test func writeReadRemove() throws {
        try withSandbox { sandbox in
            let journal = VaultJournal(directory: sandbox.journalDirectory)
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

    @Test func listsOnlyJournalFilesInFixedOrder() throws {
        try withSandbox { sandbox in
            let journal = VaultJournal(directory: sandbox.journalDirectory)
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

    @Test func unreadableFileThrows() throws {
        try withSandbox { sandbox in
            let journal = VaultJournal(directory: sandbox.journalDirectory)
            try FileManager.default.createDirectory(at: sandbox.journalDirectory, withIntermediateDirectories: true)
            let file = sandbox.journalDirectory.appendingPathComponent("broken.json")
            try Data("not json".utf8).write(to: file)
            #expect(throws: (any Error).self) { try journal.read(file) }
        }
    }

    @Test func directoryThatIsAFileThrows() throws {
        try withSandbox { sandbox in
            try Data().write(to: sandbox.journalDirectory)
            #expect(throws: (any Error).self) { try VaultJournal(directory: sandbox.journalDirectory).pendingFiles() }
        }
    }
}
