import Foundation
import LatchFoldTestSupport
import Testing
@testable import LatchFoldCore

/// Eigener Ordner je Test unter dem temporären Verzeichnis, am Ende entfernt.
private func withTemporaryDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("latchfold-core-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }
    try body(directory)
}

private func permissions(of url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require(attributes[.posixPermissions] as? Int)
}

@Suite struct FileBlobStoreTests {
    @Test func missingFileMeansNoBlob() throws {
        try withTemporaryDirectory { directory in
            let store = FileBlobStore(url: directory.appendingPathComponent("config.bin"))
            let missing = try store.loadBlob()
            #expect(missing == nil)
            #expect(store.url.lastPathComponent == "config.bin")
        }
    }

    @Test func storeThenLoad() throws {
        try withTemporaryDirectory { directory in
            let store = FileBlobStore(url: directory.appendingPathComponent("config.bin"))
            try store.storeBlob(Data([1, 2, 3]))
            #expect(try store.loadBlob() == Data([1, 2, 3]))
        }
    }

    @Test func createsMissingDirectoriesPrivately() throws {
        try withTemporaryDirectory { directory in
            let nested = directory.appendingPathComponent("a/b", isDirectory: true)
            let store = FileBlobStore(url: nested.appendingPathComponent("config.bin"))
            try store.storeBlob(Data([1]))
            #expect(try permissions(of: nested) == 0o700)
            #expect(try permissions(of: nested.deletingLastPathComponent()) == 0o700)
            #expect(try permissions(of: store.url) == 0o600)
        }
    }

    @Test func replacesTheWholeFileAndLeavesNoTemporaryFile() throws {
        try withTemporaryDirectory { directory in
            let store = FileBlobStore(url: directory.appendingPathComponent("config.bin"))
            try store.storeBlob(Data(repeating: 1, count: 4096))
            try store.storeBlob(Data([2]))
            #expect(try store.loadBlob() == Data([2]))
            #expect(try permissions(of: store.url) == 0o600)
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["config.bin"])
        }
    }

    /// Eine vorhandene Datei mit offeneren Rechten wird durch eine mit 0600 ersetzt.
    @Test func tightensPermissionsOfAnExistingFile() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.bin")
            #expect(FileManager.default.createFile(atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o644]))
            try FileBlobStore(url: url).storeBlob(Data([1]))
            #expect(try permissions(of: url) == 0o600)
        }
    }

    /// Gelesen wird nur eine gewöhnliche Datei. Ein symbolischer Link wird nicht verfolgt, auch
    /// nicht zu einer Datei mit gültigem Inhalt, und einer auf `/dev/zero` hängt nichts auf.
    @Test func readsNothingThroughASymbolicLink() throws {
        try withTemporaryDirectory { directory in
            let real = directory.appendingPathComponent("real.bin")
            try Data([1, 2, 3]).write(to: real)
            for (name, destination) in [("to-file", real.path), ("to-zero", "/dev/zero"), ("dangling", "/nonexistent")] {
                let link = directory.appendingPathComponent(name)
                try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: destination)
                #expect(throws: BlobStoreError.notARegularFile, "\(name)") { try FileBlobStore(url: link).loadBlob() }
            }
            #expect(try FileBlobStore(url: real).loadBlob() == Data([1, 2, 3]))
        }
    }

    /// Eine FIFO anstelle der Datei: das Öffnen wartet nicht auf einen Schreiber.
    @Test func aPipeIsRefusedWithoutWaiting() throws {
        try withTemporaryDirectory { directory in
            let pipe = directory.appendingPathComponent("config.bin")
            #expect(mkfifo(pipe.path, 0o600) == 0)
            #expect(throws: BlobStoreError.notARegularFile) { try FileBlobStore(url: pipe).loadBlob() }
            #expect(throws: BlobStoreError.notARegularFile) { try FileBlobStore(url: directory).loadBlob() }
        }
    }

    /// Bis zur Obergrenze wird gelesen, ein Byte darüber nicht mehr.
    @Test func refusesFilesAboveTheLimit() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.bin")
            try Data(repeating: 7, count: 4096).write(to: url)
            #expect(try FileBlobStore(url: url, maximumBytes: 4096).loadBlob()?.count == 4096)
            #expect(throws: BlobStoreError.tooLarge(bytes: 4096, maximumBytes: 4095)) {
                try FileBlobStore(url: url, maximumBytes: 4095).loadBlob()
            }
            try Data().write(to: url)
            #expect(try FileBlobStore(url: url, maximumBytes: 0).loadBlob() == Data())
            #expect(FileBlobStore(url: url).maximumBytes == FileBlobStore.defaultMaximumBytes)
        }
    }

    /// Eine Datei ohne Leserecht ist ein Fehler des Systems, kein fehlender Blob.
    @Test func fileWithoutReadPermissionIsReported() throws {
        try withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("config.bin")
            #expect(FileManager.default.createFile(atPath: url.path, contents: Data([1]), attributes: [.posixPermissions: 0o000]))
            #expect { try FileBlobStore(url: url).loadBlob() } throws: { error in
                (error as NSError).domain == NSPOSIXErrorDomain && (error as NSError).code == Int(EACCES)
            }
        }
    }

    @Test func unreadableTargetIsAnErrorNotAnEmptyResult() throws {
        try withTemporaryDirectory { directory in
            #expect(throws: (any Error).self) { try FileBlobStore(url: directory).loadBlob() }
        }
    }

    @Test func parentThatIsAFileIsReported() throws {
        try withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent("plain")
            try Data().write(to: file)
            let store = FileBlobStore(url: file.appendingPathComponent("config.bin"))
            #expect(throws: (any Error).self) { try store.storeBlob(Data([1])) }
        }
    }

    @Test func readOnlyDirectoryIsReported() throws {
        try withTemporaryDirectory { directory in
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            let store = FileBlobStore(url: directory.appendingPathComponent("config.bin"))
            #expect(throws: CocoaError.self) { try store.storeBlob(Data([1])) }
        }
    }

    /// Das Ziel ist ein Ordner mit Inhalt: `rename` scheitert, die Nachbardatei verschwindet wieder.
    @Test func failedReplaceCleansUp() throws {
        try withTemporaryDirectory { directory in
            let target = directory.appendingPathComponent("config.bin", isDirectory: true)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try Data().write(to: target.appendingPathComponent("child"))
            #expect(throws: POSIXError.self) { try FileBlobStore(url: target).storeBlob(Data([1])) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["config.bin"])
        }
    }

    @Test func servesAsBlobStoreOfTheConfiguration() throws {
        try withTemporaryDirectory { directory in
            let locations = StorageLocations(directory: directory.appendingPathComponent("LatchFold"))
            let store = ConfigurationStore(
                keys: HardwareConfigurationKeyStore(
                    keys: SoftwareKeyProvider(), record: FileBlobStore(url: locations.configurationKey)
                ),
                blobs: FileBlobStore(url: locations.configuration)
            )
            var generator = SeededGenerator()
            let configuration = try AppConfigurationTests.sample()
            #expect(try store.load() == AppConfiguration())
            try store.save(configuration, using: &generator)
            #expect(try store.load() == configuration)
            #expect(try permissions(of: locations.directory) == 0o700)
            #expect(try Data(contentsOf: locations.configuration).range(of: Data("Tax".utf8)) == nil)
        }
    }
}

@Suite struct StorageLocationsTests {
    @Test func fileNames() {
        let locations = StorageLocations(directory: URL(fileURLWithPath: "/tmp/x"))
        #expect(locations.directory.path == "/tmp/x")
        #expect(locations.configuration.path == "/tmp/x/config.bin")
        #expect(locations.configurationKey.path == "/tmp/x/config-key.json")
        #expect(locations.journal.path == "/tmp/x/journal")
        // Neben dem Ordner der Journale, nicht darin.
        #expect(locations.journalKey.path == "/tmp/x/journal-key.json")
        #expect(locations == StorageLocations(directory: URL(fileURLWithPath: "/tmp/x")))
    }

    @Test func standardLiesInApplicationSupport() throws {
        let locations = try StorageLocations.standard()
        #expect(locations.directory.path == NSHomeDirectory() + "/Library/Application Support/LatchFold")
    }
}

@Suite struct FolderPathTests {
    @Test func resolvesSymbolicLinksLikeTheKernel() {
        #expect(FolderPath.resolved(URL(fileURLWithPath: "/var")) == "/private/var")
        #expect(FolderPath.resolved(URL(fileURLWithPath: "/tmp/")) == "/private/tmp")
        #expect(FolderPath.resolved(URL(fileURLWithPath: "/usr/bin/../bin")) == "/usr/bin")
    }

    @Test func fallsBackToTheCleanedPathWhenNothingIsThere() {
        #expect(FolderPath.resolved(URL(fileURLWithPath: "/nonexistent/a/../b")) == "/nonexistent/b")
    }

    /// Jede Schreibweise desselben Ordners führt auf denselben Pfad, ob es ihn gibt oder nicht.
    @Test(arguments: [
        ("/tmp/Tax 2026", "/private/tmp/Tax 2026"),
        ("/private/tmp/Tax 2026", "/private/tmp/Tax 2026"),
        ("/tmp/./Other/../Tax 2026/", "/private/tmp/Tax 2026"),
        ("/var/folders", "/private/var/folders"),
        ("/tmp", "/tmp"),
        ("/", "/"),
        ("/Volumes/Ejected Disk/Tax", "/Volumes/Ejected Disk/Tax"),
        ("/Volumes//Ejected Disk/x/../Tax", "/Volumes/Ejected Disk/Tax"),
    ])
    func canonicalResolvesTheSurroundingFolder(input: String, expected: String) {
        #expect(FolderPath.canonical(input) == expected)
        #expect(FolderPath.canonical(URL(fileURLWithPath: input)).path == expected)
        #expect(FolderPath.canonical(FolderPath.canonical(input)) == expected)
    }

    /// Ein symbolischer Link im Weg wird aufgelöst, einer an der Stelle des Ordners nicht.
    @Test func resolvesLinksInTheParentButNotTheFolderItself() throws {
        let files = FileManager.default
        let root = URL(fileURLWithPath: FolderPath.resolved(files.temporaryDirectory))
            .appendingPathComponent("latchfold-path-tests-" + UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: root.appendingPathComponent("real/Tax"), withIntermediateDirectories: true)
        try files.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: "real")
        try files.createSymbolicLink(atPath: root.appendingPathComponent("real/alias").path, withDestinationPath: "Tax")

        #expect(FolderPath.canonical(root.path + "/link/Tax") == root.path + "/real/Tax")
        #expect(FolderPath.canonical(root.path + "/link/Locked later") == root.path + "/real/Locked later")
        #expect(FolderPath.canonical(root.path + "/link/alias") == root.path + "/real/alias")
    }
}
