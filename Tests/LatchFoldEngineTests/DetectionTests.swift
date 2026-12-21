import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldEngine

@Suite struct SyncLocationDetectorTests {
    private let home = URL(fileURLWithPath: "/Users/test")

    /// Ein Detektor, dem das System nur meldet, was der Test vorgibt.
    private func detector(domains: [String: String] = [:], ubiquitous: Set<String> = []) -> SyncLocationDetector {
        SyncLocationDetector(home: home, domainIdentifier: { domains[$0.path] }, isUbiquitous: { ubiquitous.contains($0.path) })
    }

    @Test func servicesHaveStableNames() {
        #expect(SyncService.allCases.map(\.rawValue) == ["iCloudDrive", "dropbox", "oneDrive", "googleDrive", "other"])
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
        ("Library/CloudStorage/Box-Box/Tax", .other),
        ("Library/CloudStorage/Nextcloud-user@example.com", .other),
        ("Dropbox/Tax", .dropbox),
        ("Dropbox (Personal)/Tax", .dropbox),
        ("OneDrive/Tax", .oneDrive),
        ("OneDrive - Contoso AG/Tax", .oneDrive),
        ("Google Drive/Tax", .googleDrive),
        ("Nextcloud/Tax", .other),
        ("ownCloud/Tax", .other),
        ("MEGA", .other),
    ])
    func knownLocations(relativePath: String, expected: SyncService) {
        #expect(detector().service(for: home.appendingPathComponent(relativePath)) == expected)
    }

    @Test(arguments: [
        "Tax", "Projects/Tax", "Library/Application Support/Tax", "Library/CloudStorage",
        "DropboxOld/Tax", "OneDriveOld/Tax", "Google Drive Backup/Tax", "Library/Mobile Documents Backup/Tax",
        "Projects/Dropbox/Tax", "Nextcloud Backup/Tax", "Movies/MEGA",
    ])
    func ordinaryLocations(relativePath: String) {
        #expect(detector().service(for: home.appendingPathComponent(relativePath)) == nil)
    }

    /// Die festen Orte gelten nur unter dem Benutzerordner. Was das System meldet, gilt überall.
    @Test func outsideTheHomeFolderOnlyTheSystemCounts() {
        #expect(detector().service(for: URL(fileURLWithPath: "/Volumes/Stick/Dropbox/Tax")) == nil)
        #expect(detector().service(for: URL(fileURLWithPath: "/Users/testing/Dropbox/Tax")) == nil)
        #expect(detector().service(for: home) == nil)
        #expect(detector().service(for: URL(fileURLWithPath: "/")) == nil)

        let external = detector(domains: ["/Volumes/Stick/Cloud": "com.box.desktop.fileprovider/1"])
        #expect(external.service(for: URL(fileURLWithPath: "/Volumes/Stick/Cloud/Tax")) == .other)
        #expect(external.service(for: URL(fileURLWithPath: "/Volumes/Stick/Local/Tax")) == nil)
        let moved = detector(ubiquitous: ["/Volumes/Stick/iCloud"])
        #expect(moved.service(for: URL(fileURLWithPath: "/Volumes/Stick/iCloud/Tax/2026")) == .iCloudDrive)
    }

    /// `~/Documents` in iCloud Drive: der Ordner selbst trägt die Kennung, nicht der Pfad.
    @Test func ancestorMarkedByAFileProviderCounts() {
        let marked = detector(domains: ["/Users/test/Documents": "com.apple.CloudDocs.iCloudDriveFileProvider/ABC"])
        #expect(marked.service(for: home.appendingPathComponent("Documents/Tax/2026")) == .iCloudDrive)
        #expect(marked.service(for: home.appendingPathComponent("Documents")) == .iCloudDrive)
        #expect(marked.service(for: home.appendingPathComponent("Desktop/Tax")) == nil)
    }

    /// Dasselbe über die Angabe des Systems, wenn die Kennung fehlt: "Schreibtisch und Dokumente".
    @Test func ubiquitousAncestorCountsAsICloudDrive() {
        let synced = detector(ubiquitous: ["/Users/test/Documents", "/Users/test/Desktop"])
        #expect(synced.service(for: home.appendingPathComponent("Documents/Tax/2026")) == .iCloudDrive)
        #expect(synced.service(for: home.appendingPathComponent("Desktop")) == .iCloudDrive)
        #expect(synced.service(for: home.appendingPathComponent("Pictures/Tax")) == nil)
        // Eine Kennung geht vor: sie nennt den Dienst.
        let both = detector(
            domains: ["/Users/test/Documents": "com.microsoft.OneDrive-mac.FileProvider/x"],
            ubiquitous: ["/Users/test/Documents"]
        )
        #expect(both.service(for: home.appendingPathComponent("Documents/Tax")) == .oneDrive)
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
        ("com.box.desktop.fileprovider", .other),
        ("Nextcloud", .other),
    ])
    func domainIdentifiers(identifier: String, expected: SyncService) {
        #expect(SyncLocationDetector.service(forDomainIdentifier: identifier) == expected)
    }

    @Test func anEmptyDomainIdentifierIsNoService() {
        #expect(SyncLocationDetector.service(forDomainIdentifier: "") == nil)
    }

    @Test func relativePathRules() {
        #expect(SyncLocationDetector.service(forRelativePath: []) == nil)
        #expect(SyncLocationDetector.service(forRelativePath: ["Dropbox"]) == .dropbox)
        #expect(SyncLocationDetector.service(forRelativePath: ["Nextcloud"]) == .other)
        #expect(SyncLocationDetector.service(forRelativePath: ["Tax"]) == nil)
        #expect(SyncLocationDetector.service(forRelativePath: ["Library", "Mobile Documents"]) == .iCloudDrive)
        #expect(SyncLocationDetector.service(forRelativePath: ["Library", "CloudStorage", "OneDrive-x"]) == .oneDrive)
        #expect(SyncLocationDetector.service(forRelativePath: ["Library", "CloudStorage", "Box-Box"]) == .other)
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

    /// Ein gewöhnlicher Ordner liegt nicht in iCloud, ein fehlender auch nicht.
    @Test func asksTheSystemWhetherAFolderIsInICloud() throws {
        try withSandbox { sandbox in
            #expect(!SyncLocationDetector.readIsUbiquitous(sandbox.root))
            #expect(!SyncLocationDetector.readIsUbiquitous(sandbox.url("missing")))
        }
    }

    /// Ein symbolischer Link in einen abgeglichenen Bereich zählt wie sein Ziel, auf dem Weg
    /// zum Ordner und als Ordner selbst.
    @Test func symbolicLinksAreResolvedFirst() throws {
        try withSandbox { sandbox in
            let target = sandbox.url("Dropbox/Tax/2026")
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let projects = sandbox.url("Projects")
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
            let link = projects.appendingPathComponent("Shortcut")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: sandbox.url("Dropbox/Tax"))
            let detector = SyncLocationDetector(home: sandbox.root, domainIdentifier: { _ in nil }, isUbiquitous: { _ in false })
            #expect(detector.service(for: link) == .dropbox)
            #expect(detector.service(for: link.appendingPathComponent("2026")) == .dropbox)
            #expect(detector.service(for: projects) == nil)
        }
    }

    /// Die Vorgaben: echter Benutzerordner, echte Abfragen. Der temporäre Ordner liegt nicht darunter.
    @Test func defaultsUseTheRealHomeFolder() throws {
        try withSandbox { sandbox in
            #expect(SyncLocationDetector().service(for: sandbox.root) == nil)
            let legacyDropbox = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Dropbox")
            #expect(SyncLocationDetector().service(for: legacyDropbox) == .dropbox)
        }
    }
}

/// Tests laufen nebeneinander und starten Werkzeuge. Ein eben gestartetes Kind trägt für einen
/// Augenblick die Deskriptoren dieses Prozesses, bis es sein Programm lädt, und hat so lange
/// keinen Namen: der Scanner meldet es als `pid 123`. Gelesen wird, bis kein solches Kind mehr
/// gemeldet ist. Ein Programm mit Namen, das wirklich etwas offen hält, bleibt gemeldet.
private func settled(_ scan: () -> OpenFilesReport) -> OpenFilesReport {
    var report = scan()
    for _ in 0 ..< 40 where report.processNames.contains(where: { $0.hasPrefix("pid ") }) {
        usleep(50000)
        report = scan()
    }
    return report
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
            let report = settled { OpenFileScanner.scan(below: folder) }
            #expect(report.hasOpenFiles)
            #expect(report.processNames == [OpenFileScanner.name(of: getpid())])
            // Der Kernel führt `/var` als `/private/var`. Beide Schreibweisen meinen denselben Ordner.
            let throughLink = folder.standardizedFileURL
            #expect(throughLink.path != FolderPath.resolved(folder))
            #expect(OpenFileScanner.scan(below: throughLink).hasOpenFiles)
            try handle.close()
            #expect(!settled { OpenFileScanner.scan(below: folder) }.hasOpenFiles)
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
            #expect(settled { OpenFileScanner.scanWriters(below: folder) }.hasOpenFiles == writes)
            if writes {
                #expect(settled { OpenFileScanner.scanWriters(below: folder) }.processNames == [OpenFileScanner.name(of: getpid())])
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
            #expect(!settled { OpenFileScanner.scanWriters(below: folder) }.hasOpenFiles)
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
            #expect(!settled { OpenFileScanner.scan(below: sandbox.url("Tax")) }.hasOpenFiles)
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
