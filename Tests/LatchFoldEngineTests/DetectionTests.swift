import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldEngine

@Suite struct SyncLocationDetectorTests {
    private let home = URL(fileURLWithPath: "/Users/test")

    private func detector(domains: [String: String] = [:]) -> SyncLocationDetector {
        SyncLocationDetector(home: home) { domains[$0.path] }
    }

    @Test func servicesHaveStableNames() {
        #expect(SyncService.allCases.map(\.rawValue) == ["iCloudDrive", "dropbox", "oneDrive", "googleDrive"])
    }

    @Test(arguments: [
        ("Library/Mobile Documents/com~apple~CloudDocs/Tax", SyncService.iCloudDrive),
        ("Library/Mobile Documents", .iCloudDrive),
        ("Library/CloudStorage/Dropbox/Tax", .dropbox),
        ("Library/CloudStorage/Dropbox-Personal/Tax", .dropbox),
        ("Library/CloudStorage/OneDrive-Personal/Tax", .oneDrive),
        ("Library/CloudStorage/OneDrive-ContosoAG/Deep/Tax", .oneDrive),
        ("Library/CloudStorage/GoogleDrive-user@example.com/My Drive/Tax", .googleDrive),
        ("Library/CloudStorage/iCloudDrive-iCloudDrive/Tax", .iCloudDrive),
        ("Dropbox/Tax", .dropbox),
        ("Dropbox (Personal)/Tax", .dropbox),
        ("OneDrive/Tax", .oneDrive),
        ("OneDrive - Contoso AG/Tax", .oneDrive),
        ("Google Drive/Tax", .googleDrive),
    ])
    func knownLocations(relativePath: String, expected: SyncService) {
        #expect(detector().service(for: home.appendingPathComponent(relativePath)) == expected)
    }

    @Test(arguments: [
        "Tax", "Projects/Tax", "Library/Application Support/Tax", "Library/CloudStorage",
        "Library/CloudStorage/Box-Box/Tax", "DropboxOld/Tax",
        "OneDriveOld/Tax", "Google Drive Backup/Tax", "Library/Mobile Documents Backup/Tax",
    ])
    func ordinaryLocations(relativePath: String) {
        #expect(detector().service(for: home.appendingPathComponent(relativePath)) == nil)
    }

    @Test func nothingOutsideTheHomeFolderCounts() {
        let everywhere = SyncLocationDetector(home: home) { _ in "com.apple.CloudDocs.iCloudDriveFileProvider/x" }
        #expect(everywhere.service(for: URL(fileURLWithPath: "/Volumes/Stick/Dropbox/Tax")) == nil)
        #expect(everywhere.service(for: URL(fileURLWithPath: "/Users/testing/Dropbox/Tax")) == nil)
        #expect(everywhere.service(for: home) == nil)
    }

    /// `~/Documents` in iCloud Drive: der Ordner selbst trägt die Kennung, nicht der Pfad.
    @Test func ancestorMarkedByAFileProviderCounts() {
        let marked = detector(domains: ["/Users/test/Documents": "com.apple.CloudDocs.iCloudDriveFileProvider/ABC"])
        #expect(marked.service(for: home.appendingPathComponent("Documents/Tax/2026")) == .iCloudDrive)
        #expect(marked.service(for: home.appendingPathComponent("Documents")) == .iCloudDrive)
        #expect(marked.service(for: home.appendingPathComponent("Desktop/Tax")) == nil)
    }

    @Test(arguments: [
        ("com.apple.CloudDocs.iCloudDriveFileProvider/ABC", SyncService.iCloudDrive),
        ("com.apple.CloudDocs.MobileDocumentsFileProvider", .iCloudDrive),
        ("iCloudDrive-iCloudDrive", .iCloudDrive),
        ("com.getdropbox.dropbox.fileprovider/XYZ", .dropbox),
        ("Dropbox", .dropbox),
        ("com.microsoft.OneDrive-mac.FileProvider/Personal", .oneDrive),
        ("OneDrive-Personal", .oneDrive),
        ("com.google.drivefs.fpext/123", .googleDrive),
        ("GoogleDrive-user@example.com", .googleDrive),
    ])
    func domainIdentifiers(identifier: String, expected: SyncService) {
        #expect(SyncLocationDetector.service(forDomainIdentifier: identifier) == expected)
    }

    @Test(arguments: ["", "com.box.desktop.fileprovider", "Nextcloud"])
    func unknownDomainIdentifiers(identifier: String) {
        #expect(SyncLocationDetector.service(forDomainIdentifier: identifier) == nil)
    }

    @Test func relativePathRules() {
        #expect(SyncLocationDetector.service(forRelativePath: []) == nil)
        #expect(SyncLocationDetector.service(forRelativePath: ["Dropbox"]) == .dropbox)
        #expect(SyncLocationDetector.service(forRelativePath: ["Library", "Mobile Documents"]) == .iCloudDrive)
        #expect(SyncLocationDetector.service(forRelativePath: ["Library", "CloudStorage", "OneDrive-x"]) == .oneDrive)
        #expect(SyncLocationDetector.service(forRelativePath: ["Library", "CloudStorage", "Box-Box"]) == nil)
        #expect(SyncLocationDetector.service(forRelativePath: ["Library", "CloudStorage", "OneDrive-x", "Tax"]) == nil)
        #expect(SyncLocationDetector.service(forRelativePath: ["Library", "Preferences"]) == nil)
    }

    /// Das echte Attribut auf einem echten Ordner, wie macOS es auf `~/Documents` setzt.
    @Test func readsTheAttributeFromTheFileSystem() throws {
        try withSandbox { sandbox in
            let documents = sandbox.url("Documents")
            let folder = documents.appendingPathComponent("Tax")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            #expect(SyncLocationDetector.readDomainIdentifier(of: documents) == nil)
            #expect(SyncLocationDetector.readDomainIdentifier(of: sandbox.url("missing")) == nil)
            #expect(SyncLocationDetector(home: sandbox.root).service(for: folder) == nil)

            let identifier = "com.apple.CloudDocs.iCloudDriveFileProvider/TEST"
            let value = Array(identifier.utf8)
            #expect(setxattr(documents.path, SyncLocationDetector.domainAttributeName, value, value.count, 0, 0) == 0)
            #expect(SyncLocationDetector.domainAttributeName == "com.apple.file-provider-domain-id")
            #expect(SyncLocationDetector.readDomainIdentifier(of: documents) == identifier)
            #expect(SyncLocationDetector(home: sandbox.root).service(for: folder) == .iCloudDrive)
            #expect(SyncLocationDetector(home: sandbox.root).service(for: sandbox.url("Other")) == nil)
        }
    }

    /// Die Vorgaben: echter Benutzerordner, echtes Attribut. Der temporäre Ordner liegt nicht darunter.
    @Test func defaultsUseTheRealHomeFolder() throws {
        try withSandbox { sandbox in
            #expect(SyncLocationDetector().service(for: sandbox.root) == nil)
            let legacyDropbox = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Dropbox")
            #expect(SyncLocationDetector().service(for: legacyDropbox) == .dropbox)
        }
    }
}

@Suite struct OpenFileScannerTests {
    @Test func reportWithoutHoldersIsEmpty() throws {
        try withSandbox { sandbox in
            try sandbox.makeFolder()
            let report = OpenFileScanner.scan(below: sandbox.root)
            #expect(report == OpenFilesReport(processNames: []))
            #expect(!report.hasOpenFiles)
        }
    }

    @Test func findsAFileThisProcessHoldsOpen() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let handle = try FileHandle(forReadingFrom: folder.appendingPathComponent("sub/deep/c.txt"))
            let report = OpenFileScanner.scan(below: folder)
            #expect(report.hasOpenFiles)
            #expect(report.processNames == [OpenFileScanner.name(of: getpid())])
            // Der Kernel führt `/var` als `/private/var`. Beide Schreibweisen meinen denselben Ordner.
            let throughLink = folder.standardizedFileURL
            #expect(throughLink.path != FolderPath.resolved(folder))
            #expect(OpenFileScanner.scan(below: throughLink).hasOpenFiles)
            try handle.close()
            #expect(!OpenFileScanner.scan(below: folder).hasOpenFiles)
        }
    }

    /// Für das Sperren zählt nur, wer schreiben kann: ein Deskriptor zum Lesen, auch auf einem
    /// Ordner, hält nichts auf. Für die automatische Sperre zählt jeder.
    @Test(arguments: [
        (O_RDONLY, false), (O_RDONLY | O_NONBLOCK, false), (O_EVTONLY, false),
        (O_WRONLY, true), (O_RDWR, true), (O_WRONLY | O_APPEND, true),
    ])
    func onlyDescriptorsOpenedForWritingCountAsWriters(flags: Int32, writes: Bool) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let descriptor = open(folder.appendingPathComponent("sub/deep/c.txt").path, flags)
            #expect(descriptor >= 0)
            defer { close(descriptor) }
            #expect(OpenFileScanner.scan(below: folder).hasOpenFiles)
            #expect(OpenFileScanner.scanWriters(below: folder).hasOpenFiles == writes)
            if writes {
                #expect(OpenFileScanner.scanWriters(below: folder).processNames == [OpenFileScanner.name(of: getpid())])
            }
        }
    }

    @Test func aFolderOpenedForListingIsNoWriter() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let descriptor = open(folder.appendingPathComponent("sub").path, O_RDONLY | O_DIRECTORY)
            #expect(descriptor >= 0)
            defer { close(descriptor) }
            #expect(OpenFileScanner.scan(below: folder).hasOpenFiles)
            #expect(!OpenFileScanner.scanWriters(below: folder).hasOpenFiles)
        }
    }

    /// Ein Ordner mit gleichem Namensanfang daneben zählt nicht dazu.
    @Test func neighbourWithTheSamePrefixDoesNotCount() throws {
        try withSandbox { sandbox in
            let files = FileManager.default
            try files.createDirectory(at: sandbox.url("Tax"), withIntermediateDirectories: false)
            try files.createDirectory(at: sandbox.url("Tax 2026"), withIntermediateDirectories: false)
            try Data("x".utf8).write(to: sandbox.url("Tax 2026/a.txt"))
            let handle = try FileHandle(forReadingFrom: sandbox.url("Tax 2026/a.txt"))
            defer { try? handle.close() }
            #expect(!OpenFileScanner.scan(below: sandbox.url("Tax")).hasOpenFiles)
            #expect(OpenFileScanner.scan(below: sandbox.url("Tax 2026")).hasOpenFiles)
        }
    }

    /// Ein Prozess, der nur sein Arbeitsverzeichnis im Ordner hat, hält ihn ebenfalls belegt.
    @Test func findsAProcessWithItsWorkingDirectoryInside() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let sleeper = Process()
            sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
            sleeper.arguments = ["30"]
            sleeper.currentDirectoryURL = folder.appendingPathComponent("sub")
            try sleeper.run()
            defer {
                sleeper.terminate()
                sleeper.waitUntilExit()
            }
            #expect(OpenFileScanner.paths(heldBy: sleeper.processIdentifier).first == FolderPath.resolved(folder.appendingPathComponent("sub")))
            #expect(OpenFileScanner.scan(below: folder) == OpenFilesReport(processNames: ["sleep"]))
            // Auch für das Sperren: wer im Ordner steht, legt mit relativem Pfad dort Dateien an.
            #expect(OpenFileScanner.scanWriters(below: folder) == OpenFilesReport(processNames: ["sleep"]))
        }
    }

    @Test func listsProcesses() {
        let pids = OpenFileScanner.processIdentifiers()
        #expect(pids.contains(getpid()))
        #expect(pids.contains(1))
        #expect(pids.allSatisfy { $0 > 0 })
        #expect(Set(pids).count == pids.count)
    }

    @Test func pathsOfThisProcessStartWithItsWorkingDirectory() {
        let paths = OpenFileScanner.paths(heldBy: getpid())
        #expect(paths.first == FolderPath.resolved(URL(fileURLWithPath: FileManager.default.currentDirectoryPath)))
    }

    /// Prozesse anderer Benutzer und nicht vorhandene Prozesse sind nicht einsehbar.
    @Test func uninspectableProcessesYieldNothing() {
        #expect(OpenFileScanner.paths(heldBy: 1).isEmpty)
        #expect(OpenFileScanner.paths(heldBy: 0x3FFF_FFF0).isEmpty)
    }

    @Test func namesProcesses() {
        #expect(OpenFileScanner.name(of: 1) == "launchd")
        #expect(OpenFileScanner.name(of: getpid()) == URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent)
        #expect(OpenFileScanner.name(of: 0x3FFF_FFF0) == "pid 1073741808")
    }
}
