import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldEngine

/// Ob irgendeine Datei unter `directory` die Bytes von `needle` enthält.
private func containsPlaintext(_ needle: String, below directory: URL) throws -> Bool {
    let pattern = Data(needle.utf8)
    for path in try FileManager.default.subpathsOfDirectory(atPath: directory.path) {
        let file = directory.appendingPathComponent(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            continue
        }
        if try Data(contentsOf: file).range(of: pattern) != nil { return true }
    }
    return false
}

private func visibleNames(in directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
}

/// Echte verschlüsselte Images in einem temporären Ordner.
@Suite(.serialized) struct VaultEngineRoundTripTests {
    @Test(arguments: ToolKind.allCases)
    func lockUnlockModifyRelockUnlock(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine(images: kind.tool)
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let recorder = StepRecorder()

            // Sperren: der Klartext ist weg, übrig ist das Paket.
            let package = try engine.lock(
                folder: folder, header: vault.header, folderKey: vault.folderKey, progress: recorder.handle
            )
            #expect(recorder.steps == VaultStep.lockSequence)
            #expect(package.url.path == sandbox.url("Tax 2026.latchfold").path)
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
            #expect(try visibleNames(in: package.url) == ["data.sparsebundle", "header.json"])
            try #expect(visibleNames(in: sandbox.journalDirectory).isEmpty)
            #expect(try package.readHeader().forgettingVolume == vault.header)
            #expect(try !containsPlaintext(Sandbox.marker, below: package.url))
            #expect(try package.url.resourceValues(forKeys: [.hasHiddenExtensionKey]).hasHiddenExtension == true)
            #expect(!engine.isUnlocked(package))

            // Entsperren: derselbe Inhalt am selben Ort, das Paket ausgeblendet.
            let mountpoint = try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(mountpoint.path == folder.path)
            #expect(engine.isUnlocked(package))
            #expect(try isHidden(package.url))
            #expect(try contents(of: folder) == original)
            #expect(try folder.resourceValues(forKeys: [.volumeNameKey]).volumeName == "Tax 2026")
            #expect(exists(folder.appendingPathComponent(".VolumeIcon.icns")))
            #expect(FinderInfo.hasCustomIcon(at: folder))
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("a.txt").path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(getxattr(folder.appendingPathComponent("a.txt").path, "ch.bebamu.test", nil, 0, 0, 0) == 4)

            // Ändern im entsperrten Zustand: neu, geändert, gelöscht.
            try Data("new".utf8).write(to: folder.appendingPathComponent("sub/new.txt"))
            try Data("changed".utf8).write(to: folder.appendingPathComponent("a.txt"))
            try FileManager.default.removeItem(at: folder.appendingPathComponent("sub/deep"))
            let modified = try contents(of: folder)
            #expect(modified != original)

            // Wieder sperren: Ordner weg, Paket sichtbar.
            try engine.relock(package: package)
            #expect(!engine.isUnlocked(package))
            #expect(!exists(folder))
            #expect(try !isHidden(package.url))
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])

            // Erneut entsperren: die Änderungen sind da.
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: folder) == modified)
            #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "changed")
            try engine.relock(package: package)
        }
    }

    /// Ein Image, das mehr als zur Hälfte gefüllt ist, wächst beim Entsperren auf das Doppelte.
    @Test(arguments: ToolKind.allCases)
    func mostlyFullImageGrowsOnUnlock(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let megabyte: Int64 = 1 << 20
            // Eine Disk von 256 MiB: so klein wird auch das Image.
            let small = sandbox.engine(images: kind.tool, space: FixedSpace(available: 256 * megabyte, total: 256 * megabyte))
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let package = try small.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            func capacity() throws -> Int64 { try SystemVolumeSpace().space(at: folder).totalBytes }

            // Halb leer: es bleibt, wie es ist.
            try small.unlock(package: package, folderKey: vault.folderKey)
            let before = try capacity()
            #expect(before <= 256 * megabyte)
            try small.relock(package: package)

            // Fast voll gemeldet, auf einer Disk von 1 GiB: verdoppelt.
            let full = sandbox.engine(images: kind.tool, space: SpaceByPath(
                mountpoint: folder,
                image: VolumeSpace(availableBytes: megabyte, totalBytes: 256 * megabyte),
                host: VolumeSpace(availableBytes: 1 << 30, totalBytes: 1 << 30)
            ))
            try full.unlock(package: package, folderKey: vault.folderKey)
            #expect(try capacity() > before + 200 * megabyte)
            #expect(try contents(of: folder) == original)
            try full.relock(package: package)
        }
    }

    /// Scheitert das Vergrössern, ist der Ordner trotzdem entsperrt und unverändert.
    @Test func failedGrowthStillUnlocks() throws {
        try withSandbox { sandbox in
            let megabyte: Int64 = 1 << 20
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let package = try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            let tool = ResizeRefusingTool()
            let engine = sandbox.engine(images: tool, space: SpaceByPath(
                mountpoint: folder,
                image: VolumeSpace(availableBytes: megabyte, totalBytes: 256 * megabyte),
                host: VolumeSpace(availableBytes: 1 << 30, totalBytes: 1 << 30)
            ))
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(tool.resizeRequests.value == [512 * megabyte])
            #expect(engine.isUnlocked(package))
            #expect(try contents(of: folder) == original)
            try engine.relock(package: package)
        }
    }

    /// Solange ein Prozess eine Datei offen hält, wird nicht gesperrt und nichts erzwungen.
    @Test func relockFailsWhileAFileIsOpen() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(!OpenFileScanner.scan(below: folder).hasOpenFiles)

            let handle = try FileHandle(forReadingFrom: folder.appendingPathComponent("a.txt"))
            let report = OpenFileScanner.scan(below: folder)
            #expect(report.hasOpenFiles)
            #expect(report.processNames == [OpenFileScanner.name(of: getpid())])

            #expect(throws: DiskImageError.inUse) { try engine.relock(package: package) }
            #expect(engine.isUnlocked(package))
            #expect(try isHidden(package.url))
            #expect(try handle.readToEnd() != nil)

            try handle.close()
            #expect(!OpenFileScanner.scan(below: folder).hasOpenFiles)
            try engine.relock(package: package)
            #expect(!exists(folder))
        }
    }

    @Test func unlockWithWrongKeyChangesNothing() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            var generator = SystemRandomNumberGenerator()

            #expect(throws: DiskImageError.wrongPassphrase) {
                try engine.unlock(package: package, folderKey: FolderKey.random(using: &generator))
            }
            #expect(!engine.isUnlocked(package))
            #expect(!exists(package.folder))
            #expect(try !isHidden(package.url))
        }
    }

    @Test func unlockPreconditions() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)

            // Am Ort des Ordners liegt etwas Fremdes.
            try FileManager.default.createDirectory(at: package.folder, withIntermediateDirectories: false)
            try Data("x".utf8).write(to: package.folder.appendingPathComponent("foreign.txt"))
            #expect(throws: VaultError.mountpointOccupied(package.folder.path)) {
                try engine.unlock(package: package, folderKey: vault.folderKey)
            }
            #expect(exists(package.folder.appendingPathComponent("foreign.txt")))
            try FileManager.default.removeItem(at: package.folder)

            // Eine Datei statt eines Ordners.
            try Data("x".utf8).write(to: package.folder)
            #expect(throws: VaultError.mountpointOccupied(package.folder.path)) {
                try engine.unlock(package: package, folderKey: vault.folderKey)
            }
            try FileManager.default.removeItem(at: package.folder)

            // Ein leerer Ordner vom letzten Entsperren, in dem Finder nur seine Datei hinterlassen hat.
            try FileManager.default.createDirectory(at: package.folder, withIntermediateDirectories: false)
            try Data().write(to: package.folder.appendingPathComponent(".DS_Store"))
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(engine.isUnlocked(package))

            #expect(throws: VaultError.alreadyUnlocked) { try engine.unlock(package: package, folderKey: vault.folderKey) }
            #expect(engine.isUnlocked(package))
            try engine.relock(package: package)

            // Ohne Image ist es kein Paket.
            let empty = try VaultPackage(url: sandbox.url("Empty.latchfold"))
            try empty.writeHeader(vault.header)
            #expect(throws: VaultError.notAPackage(empty.url.path)) {
                try engine.unlock(package: empty, folderKey: vault.folderKey)
            }
        }
    }

    /// Jemand löst nur das Volume: der Ordner ist weg, das entschlüsselte Gerät hängt noch.
    /// Das gilt weiter als entsperrt, und Sperren hängt das Gerät ab.
    @Test(arguments: ToolKind.allCases)
    func attachedDeviceWithoutVolumeCountsAsUnlocked(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine(images: kind.tool)
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            let unmountVolumeOnly = Command(executable: "/usr/sbin/diskutil", arguments: ["unmount", folder.path])

            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try ProcessCommandRunner().run(unmountVolumeOnly).exitCode == 0)
            #expect(!engine.isMounted(package) && engine.isUnlocked(package))

            // Entsperren aus dieser Lage hängt das alte Gerät ab und beginnt neu.
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(engine.isMounted(package))
            #expect(try contents(of: folder) == original)

            #expect(try ProcessCommandRunner().run(unmountVolumeOnly).exitCode == 0)
            try engine.relock(package: package)
            #expect(!engine.isUnlocked(package) && !exists(folder))
            #expect(try !isHidden(package.url))

            // Auch beim Vernichten bleibt kein Gerät zurück.
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try ProcessCommandRunner().run(unmountVolumeOnly).exitCode == 0)
            try engine.destroy(package: package)
            #expect(!kind.tool.isAttached(image: package.url.appendingPathComponent("data.sparsebundle")))
            #expect(!exists(package.url))
        }
    }

    /// Zustand für die Meldung eines gescheiterten Tests: wo was hängt und was `hdiutil` kennt.
    private static func mountState(_ engine: VaultEngine, _ package: VaultPackage, _ erased: URL) -> String {
        let listing = (try? ProcessCommandRunner().run(Command(executable: "/usr/bin/hdiutil", arguments: ["info"])).output) ?? "?"
        let images = listing.split(separator: "\n").filter { $0.hasPrefix("image-path") || $0.hasPrefix("/dev/disk") }
        return "folder mounted \(engine.isMounted(package)), image attached \(engine.images.isAttached(image: package.image)), "
            + "folder exists \(FileManager.default.fileExists(atPath: package.folder.path)), "
            + "erased mounted \(MountTable.isMountpoint(erased)), hdiutil: \(images.joined(separator: " | "))"
    }

    /// "Volume löschen" im Finder oder im Festplattendienstprogramm: das System formatiert neu
    /// und hängt das leere Volume unter /Volumes ein. Sperren räumt das ab, und das nächste
    /// Entsperren öffnet nicht stillschweigend ein leeres Volume.
    @Test(arguments: ToolKind.allCases)
    func erasedVolumeIsNotOpenedSilently(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine(images: kind.tool)
            let folder = try sandbox.makeFolder()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            let created = try #require(try package.readHeader().volumeID)
            var expected = vault.header
            expected.volumeID = created
            #expect(try package.readHeader() == expected)

            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(VolumeRoot.identifier(at: folder) == created && !engine.hasReplacedVolume(package))
            let erased = "Erased-" + sandbox.root.lastPathComponent.suffix(8)
            let erase = Command(executable: "/usr/sbin/diskutil", arguments: ["eraseVolume", "APFS", erased, folder.path])
            #expect(try ProcessCommandRunner().run(erase).exitCode == 0)
            // macOS 27 hängt das leere Volume sofort unter /Volumes ein. macOS 26 (CI) kehrt aus
            // diskutil zurück, bevor es wieder hängt; ein Sperren in diesem Moment läuft in das
            // Einhängen hinein. Ein Mensch löscht und sperrt nicht in derselben Millisekunde,
            // darum wartet der Test, bis das System fertig ist.
            let erasedMountpoint = URL(fileURLWithPath: "/Volumes/" + erased)
            let deadline = Date().addingTimeInterval(20)
            while !(MountTable.isMountpoint(erasedMountpoint) || engine.hasReplacedVolume(package)), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.2)
            }
            #expect(MountTable.isMountpoint(erasedMountpoint) || engine.hasReplacedVolume(package),
                    "erased volume not mounted again after 20 s: mounted at folder \(engine.isMounted(package)), attached \(engine.isUnlocked(package))")
            let beforeRelock = Self.mountState(engine, package, erasedMountpoint)
            try engine.relock(package: package)
            #expect(!engine.isUnlocked(package) && !exists(folder) && !exists(erasedMountpoint),
                    "before relock: \(beforeRelock); after: \(Self.mountState(engine, package, erasedMountpoint))")

            // Entsperren und Schutz aufheben verweigern, und danach ist alles wie vorher.
            #expect(throws: VaultError.volumeReplaced) { try engine.unlock(package: package, folderKey: vault.folderKey) }
            #expect(throws: VaultError.volumeReplaced) {
                try engine.removeProtection(package: package, folderKey: vault.folderKey)
            }
            #expect(!engine.isUnlocked(package) && !exists(folder) && package.isComplete)
            #expect(try !isHidden(package.url))
            try #expect(sandbox.journal.pendingFiles().isEmpty)
            #expect(try package.readHeader().volumeID == created)

            // Mit bestätigter Warnung öffnet das leere Volume und gilt von da an als das richtige.
            try engine.unlock(package: package, folderKey: vault.folderKey, acceptingReplacedVolume: true)
            let replacement = try #require(VolumeRoot.identifier(at: folder))
            #expect(replacement != created)
            #expect(try package.readHeader().volumeID == replacement)
            #expect(try contents(of: folder).entries.isEmpty)

            // Ein Löschen an Ort und Stelle zeigt sich schon, solange der Ordner eingehängt ist.
            try package.updateHeader { $0.volumeID = created }
            #expect(engine.hasReplacedVolume(package))
            try engine.relock(package: package)
            #expect(!engine.hasReplacedVolume(package))
            try package.updateHeader { $0.volumeID = replacement }
            try engine.unlock(package: package, folderKey: vault.folderKey)
            try engine.relock(package: package)
        }
    }

    /// Pakete aus älteren Versionen kennen ihr Volume nicht. Sie lernen es beim Entsperren.
    @Test func packageWithoutVolumeIDLearnsItOnUnlock() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            try package.writeHeader(vault.header)
            #expect(try package.readHeader().volumeID == nil)
            let folder = try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(!engine.hasReplacedVolume(package))
            #expect(try package.readHeader().volumeID == VolumeRoot.identifier(at: folder))
            #expect(VolumeRoot.identifier(at: folder) != nil && VolumeRoot.identifier(at: sandbox.url("missing")) == nil)
            try engine.relock(package: package)
        }
    }

    /// Nach einem Neustart ist nichts mehr eingehängt, das Paket aber noch ausgeblendet.
    @Test func relockWithoutMountOnlyCleansUp() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            try sandbox.engine().images.detach(mountpoint: package.folder)
            #expect(exists(package.folder))
            #expect(try isHidden(package.url))

            try engine.relock(package: package)
            #expect(!exists(package.folder))
            #expect(try !isHidden(package.url))

            // Ein zweites Mal ändert nichts.
            try engine.relock(package: package)
            #expect(try !isHidden(package.url))
        }
    }

    /// Fremder Inhalt am Ort des Ordners wird nie gelöscht. Das Paket ist danach trotzdem sichtbar.
    @Test func relockKeepsForeignContent() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            try engine.images.detach(mountpoint: package.folder)
            try Data("x".utf8).write(to: package.folder.appendingPathComponent("foreign.txt"))

            #expect(throws: VaultError.mountpointOccupied(package.folder.path)) { try engine.relock(package: package) }
            #expect(exists(package.folder.appendingPathComponent("foreign.txt")))
            #expect(try !isHidden(package.url))
        }
    }

    @Test func relockOfMissingPackageThrows() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Missing.latchfold"))
            #expect(throws: (any Error).self) { try sandbox.engine().relock(package: package) }
        }
    }

    /// Wurde das Paket gesperrt umbenannt, heisst der Ordner danach wie das Paket.
    @Test func renamedPackageUnlocksUnderItsNewName() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let locked = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            let renamed = try VaultPackage(url: sandbox.url("Steuern.latchfold"))
            try FileManager.default.moveItem(at: locked.url, to: renamed.url)

            let folder = try engine.unlock(package: renamed, folderKey: vault.folderKey)
            #expect(folder.path == sandbox.url("Steuern").path)
            #expect(try sandbox.url("Steuern").resourceValues(forKeys: [.volumeNameKey]).volumeName == "Steuern")
            #expect(exists(folder.appendingPathComponent("a.txt")))
            try engine.relock(package: renamed)

            // Der neue Name steht jetzt im Image.
            let probe = sandbox.url("probe")
            try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false)
            try engine.images.attach(image: renamed.image, mountpoint: probe, passphrase: vault.folderKey.hexPassphrase)
            #expect(try probe.resourceValues(forKeys: [.volumeNameKey]).volumeName == "Steuern")
            try engine.images.detach(mountpoint: probe)
        }
    }

    /// Ohne Icon bleibt das Volume ohne eigenes Icon.
    @Test func lockWithoutIcon() throws {
        try withSandbox { sandbox in
            let engine = VaultEngine(
                images: DiskImageTools.preferred(), journalDirectory: sandbox.journalDirectory,
                journalKeys: sandbox.journalKeys, folderIcon: nil
            )
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            let folder = try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(!exists(folder.appendingPathComponent(".VolumeIcon.icns")))
            #expect(!FinderInfo.hasCustomIcon(at: folder))
            try engine.relock(package: package)
        }
    }

    @Test func lockOfEmptyFolder() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let folder = sandbox.url("Empty")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            try #expect(contents(of: folder).entries.isEmpty)
            try engine.relock(package: package)
        }
    }
}

@Suite(.serialized) struct VaultEngineLockSafetyTests {
    /// Nichts ist verändert: der Ordner wie vorher, kein Paket, kein Rest, kein Journal.
    private func expectUntouched(_ sandbox: Sandbox, folder: URL, original: TreeManifest) throws {
        #expect(try contents(of: folder) == original)
        #expect(try visibleNames(in: sandbox.root).filter { $0 != "journal" } == [folder.lastPathComponent])
        try #expect(sandbox.journal.pendingFiles().isEmpty)
        #expect(!MountTable.isMountpoint(folder))
    }

    @Test func refusesWhatIsNotAPlainFolder() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            func lock(_ url: URL) throws {
                try engine.lock(folder: url, header: vault.header, folderKey: vault.folderKey)
            }

            #expect(throws: VaultError.notAFolder(sandbox.url("missing").path)) { try lock(sandbox.url("missing")) }

            try Data("x".utf8).write(to: sandbox.url("file.txt"))
            #expect(throws: VaultError.notAFolder(sandbox.url("file.txt").path)) { try lock(sandbox.url("file.txt")) }

            let folder = try sandbox.makeFolder()
            try FileManager.default.createSymbolicLink(at: sandbox.url("alias"), withDestinationURL: folder)
            #expect(throws: VaultError.notAFolder(sandbox.url("alias").path)) { try lock(sandbox.url("alias")) }
            try #expect(sandbox.journal.pendingFiles().isEmpty)

            // Ein entsperrter Ordner ist ein Volume und lässt sich nicht noch einmal sperren.
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(throws: VaultError.notAFolder(folder.path)) { try lock(folder) }
            try engine.relock(package: package)
        }
    }

    @Test func refusesWhenThePackageOrALeftoverExists() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)

            let package = sandbox.url("Tax 2026.latchfold")
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
            #expect(throws: VaultError.destinationExists(package.path)) {
                try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            try FileManager.default.removeItem(at: package)

            // Der Ort der Kopie und der Ort, an den das Original vor dem Löschen rückt.
            for name in [".Tax 2026.latchfold-locking", ".Tax 2026.latchfold-original"] {
                let leftover = sandbox.url(name)
                try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: false)
                #expect(throws: VaultError.destinationExists(leftover.path)) {
                    try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
                }
                try FileManager.default.removeItem(at: leftover)
            }
            try expectUntouched(sandbox, folder: folder, original: original)
        }
    }

    /// Namen, die macOS auf jedem Volume selbst belegt, wären im Image nicht vom System zu trennen.
    @Test(arguments: [".Trashes", ".fseventsd", ".VolumeIcon.icns", ".Spotlight-V100"])
    func refusesReservedNamesAtTheTopLevel(name: String) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
            let vault = try TestVault.shared.get()
            #expect(throws: VaultError.reservedName(name)) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            #expect(exists(folder.appendingPathComponent(name)))
            try #expect(sandbox.journal.pendingFiles().isEmpty)
        }
    }

    /// `ditto` bliebe an einer FIFO hängen. Verweigert wird vor dem Kopieren, genannt wird der
    /// erste Eintrag in fester Reihenfolge.
    @Test func refusesPipesAndSocketsAndNamesTheFirst() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            #expect(original.firstSpecialFile == nil)
            #expect(mkfifo(folder.appendingPathComponent("sub/pipe").path, 0o600) == 0)
            #expect(mkfifo(folder.appendingPathComponent("sub/deep/later").path, 0o600) == 0)
            let vault = try TestVault.shared.get()
            for path in ["sub/deep/later", "sub/pipe"] {
                #expect(throws: VaultError.specialFile(relativePath: path)) {
                    try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
                }
                try FileManager.default.removeItem(at: folder.appendingPathComponent(path))
            }
            try expectUntouched(sandbox, folder: folder, original: original)
        }
    }

    /// Weiter unten im Baum sind dieselben Namen gewöhnlicher Inhalt.
    @Test func acceptsReservedNamesBelowTheTopLevel() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            try Data("x".utf8).write(to: folder.appendingPathComponent("sub/.Trashes"))
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: folder) == original)
            try engine.relock(package: package)
        }
    }

    /// Zu wenig Platz: gemeldet wird Bedarf und Vorrat, verändert wird nichts.
    @Test func refusesWithoutEnoughSpace() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let required = SpaceRequirement.forImage(holdingBytes: original.totalBytes)
            let vault = try TestVault.shared.get()

            let tight = sandbox.engine(space: FixedSpace(available: required - 1))
            #expect(throws: VaultError.insufficientSpace(requiredBytes: required, availableBytes: required - 1)) {
                try tight.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            try expectUntouched(sandbox, folder: folder, original: original)

            // Genau genug reicht.
            let exact = sandbox.engine(space: FixedSpace(available: required))
            let package = try exact.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(package.isComplete)
        }
    }

    @Test func spaceIsMeasuredWithReserveAndImageOverhead() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let vault = try TestVault.shared.get()
            let plan = try sandbox.engine(space: FixedSpace(available: 1 << 30, total: 1 << 30))
                .prepareLock(of: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(plan.imageCapacityBytes == 1 << 30)
            let roomy = try VaultEngine(
                images: DiskImageTools.preferred(), journalDirectory: sandbox.url("other-journal"),
                journalKeys: sandbox.journalKeys,
                space: FixedSpace(available: 1 << 39, total: 1 << 40)
            ).prepareLock(of: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(roomy.imageCapacityBytes == SpaceRequirement.minimumImageCapacityBytes)
            #expect(plan.entry == JournalEntry(
                id: plan.entry.id, marker: plan.entry.marker, operation: .lock, package: VaultPackage(protecting: folder)
            ))
            #expect(try sandbox.journal.pendingFiles().count == 1)
        }
    }

    /// Ein Header, der nicht zum Schlüssel passt, würde den Ordner für immer verschliessen.
    @Test func refusesHeaderThatDoesNotBelongToTheKey() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            var generator = SystemRandomNumberGenerator()
            #expect(throws: VaultHeaderError.folderKeyMismatch) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: .random(using: &generator))
            }
            try expectUntouched(sandbox, folder: folder, original: original)
        }
    }

    /// Weicht die Kopie ab, bleibt der Klartext und die Kopie verschwindet.
    @Test(arguments: ["a.txt", "sub/b.bin", "empty", "link"])
    func damagedCopyIsDetectedBeforeAnythingIsDeleted(victim: String) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let tampering = TamperingRunner { destination in
                let target = destination.appendingPathComponent(victim)
                var isDirectory: ObjCBool = false
                let isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) != nil
                _ = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory)
                if isLink || isDirectory.boolValue {
                    try FileManager.default.removeItem(at: target)
                } else {
                    // Gleiche Grösse, anderer Inhalt: nur der Hash bemerkt es.
                    let handle = try FileHandle(forUpdating: target)
                    try handle.write(contentsOf: Data("Z".utf8))
                    try handle.close()
                }
            }
            let engine = sandbox.engine(images: DiskutilImageTool(runner: tampering))
            #expect(throws: VaultError.verificationFailed(relativePath: victim)) {
                try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            try expectUntouched(sandbox, folder: folder, original: original)
        }
    }

    /// Ein zusätzlicher Eintrag in der Kopie fällt ebenfalls auf.
    @Test func unexpectedEntryInTheCopyIsDetected() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let tampering = TamperingRunner { destination in
                try Data("x".utf8).write(to: destination.appendingPathComponent("extra.txt"))
            }
            #expect(throws: VaultError.verificationFailed(relativePath: "extra.txt")) {
                try sandbox.engine(images: DiskutilImageTool(runner: tampering))
                    .lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            try expectUntouched(sandbox, folder: folder, original: original)
        }
    }

    /// Absturz an jedem Schritt: beim nächsten Start wird zurückgerollt oder fertiggestellt.
    @Test(arguments: VaultStep.lockSequence)
    func interruptedLockIsRecoveredAtEveryStep(step: VaultStep) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()

            // Ohne das Aufräumen von `lock`: so bleibt der Zustand wie nach einem Absturz stehen.
            let plan = try engine.prepareLock(of: folder, header: vault.header, folderKey: vault.folderKey)
            let recorder = StepRecorder(failingAt: step)
            #expect(throws: Interrupted(step: step)) {
                try engine.runLock(plan, header: vault.header, folderKey: vault.folderKey, progress: recorder.handle)
            }
            #expect(recorder.steps.last == step)
            let journalFile = sandbox.journal.file(for: plan.entry)
            #expect(exists(journalFile))

            // Vor dem Vermerk "geprüft" ist der Klartext in jedem Fall noch vollständig da.
            let committed = try #require(VaultStep.lockSequence.firstIndex(of: .committed))
            let reached = try #require(VaultStep.lockSequence.firstIndex(of: step))
            if reached < committed {
                #expect(try contents(of: folder) == original)
            }

            // Ein neuer Prozess nach dem Absturz: frische Engine, dieselben Journale.
            let afterRestart = sandbox.engine()
            let reports = try afterRestart.recoverPendingOperations()
            let expected: RecoveryOutcome = reached < committed ? .rolledBack : .completed
            #expect(reports == [RecoveryReport(journal: journalFile, outcome: expected)])
            try #expect(sandbox.journal.pendingFiles().isEmpty)
            try #expect(afterRestart.recoverPendingOperations().isEmpty)

            if reached < committed {
                try expectUntouched(sandbox, folder: folder, original: original)
            } else {
                let package = VaultPackage(protecting: folder)
                #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
                #expect(try package.readHeader().forgettingVolume == vault.header)
                try afterRestart.unlock(package: package, folderKey: vault.folderKey)
                #expect(try contents(of: folder) == original)
                try afterRestart.relock(package: package)
            }
        }
    }

    /// Bricht der Aufrufer über die Fortschrittsmeldung ab, räumt `lock` selbst auf.
    @Test func cancellingBeforeTheCommitRestoresEverything() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            #expect(throws: Interrupted(step: .contentVerified)) {
                try sandbox.engine().lock(
                    folder: folder, header: vault.header, folderKey: vault.folderKey,
                    progress: StepRecorder(failingAt: .contentVerified).handle
                )
            }
            try expectUntouched(sandbox, folder: folder, original: original)
        }
    }

    /// Nach dem Vermerk "geprüft" gibt es kein Zurück mehr: der Vorgang wird fertig und gilt als gelungen.
    @Test(arguments: [VaultStep.committed, .published, .sourceRemoved])
    func cancellingAfterTheCommitStillCompletes(step: VaultStep) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let package = try engine.lock(
                folder: folder, header: vault.header, folderKey: vault.folderKey,
                progress: StepRecorder(failingAt: step).handle
            )
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
            try #expect(sandbox.journal.pendingFiles().isEmpty)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: folder) == original)
            try engine.relock(package: package)
        }
    }

    /// Scheitert ein Werkzeug mitten im Vorgang, bleibt der Ordner, wie er war.
    @Test func toolFailureRestoresEverything() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let failing = ScriptedRunner { _ in CommandResult(exitCode: 1, errorOutput: "disk image tool is broken") }
            #expect(throws: DiskImageError.commandFailed(tool: "hdiutil", exitCode: 1, message: "disk image tool is broken")) {
                try sandbox.engine(images: HdiutilImageTool(runner: failing))
                    .lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            try expectUntouched(sandbox, folder: folder, original: original)
        }
    }
}

@Suite(.serialized) struct VaultEngineRemoveProtectionTests {
    private func lockedFolder(_ sandbox: Sandbox, engine: VaultEngine) throws -> (package: VaultPackage, vault: NewVault, original: TreeManifest) {
        let folder = try sandbox.makeFolder()
        let original = try contents(of: folder)
        let vault = try TestVault.shared.get()
        let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
        return (package, vault, original)
    }

    /// Der Ordner ist wieder ein gewöhnlicher Ordner, ohne Reste des Volumes.
    private func expectRestored(_ sandbox: Sandbox, folder: URL, content: TreeManifest) throws {
        #expect(try visibleNames(in: sandbox.root) == ["Tax 2026", "journal"])
        try #expect(sandbox.journal.pendingFiles().isEmpty)
        #expect(!MountTable.isMountpoint(folder))
        #expect(try TreeManifest.scan(folder, hashing: true) == content)
        #expect(VolumeRoot.systemNames.allSatisfy { !exists(folder.appendingPathComponent($0)) })
        #expect(!FinderInfo.hasCustomIcon(at: folder))
    }

    @Test(arguments: ToolKind.allCases)
    func roundTrip(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine(images: kind.tool)
            let (package, vault, _) = try lockedFolder(sandbox, engine: engine)

            // Im entsperrten Zustand kommt etwas dazu. Es muss mit zurückkommen.
            let folder = try engine.unlock(package: package, folderKey: vault.folderKey)
            try Data("added later".utf8).write(to: folder.appendingPathComponent("later.txt"))
            let expected = try contents(of: folder)
            #expect(throws: VaultError.alreadyUnlocked) {
                try engine.removeProtection(package: package, folderKey: vault.folderKey)
            }
            try engine.relock(package: package)

            let recorder = StepRecorder()
            let restored = try engine.removeProtection(package: package, folderKey: vault.folderKey, progress: recorder.handle)
            #expect(recorder.steps == VaultStep.removeProtectionSequence)
            #expect(restored.path == folder.path)
            try expectRestored(sandbox, folder: folder, content: expected)
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("a.txt").path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(try String(contentsOf: folder.appendingPathComponent("later.txt"), encoding: .utf8) == "added later")

            // Der Ordner lässt sich danach erneut sperren.
            let again = try TestVault.make()
            #expect(try engine.lock(folder: folder, header: again.header, folderKey: again.folderKey).isComplete)
        }
    }

    @Test func preconditions() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let (package, vault, _) = try lockedFolder(sandbox, engine: engine)

            let incomplete = try VaultPackage(url: sandbox.url("Empty.latchfold"))
            try incomplete.writeHeader(vault.header)
            #expect(throws: VaultError.notAPackage(incomplete.url.path)) {
                try engine.removeProtection(package: incomplete, folderKey: vault.folderKey)
            }
            try FileManager.default.removeItem(at: incomplete.url)

            let leftover = sandbox.url(".Tax 2026.latchfold-restoring")
            try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: false)
            #expect(throws: VaultError.destinationExists(leftover.path)) {
                try engine.removeProtection(package: package, folderKey: vault.folderKey)
            }
            try FileManager.default.removeItem(at: leftover)

            try FileManager.default.createDirectory(at: package.folder, withIntermediateDirectories: false)
            try Data("x".utf8).write(to: package.folder.appendingPathComponent("foreign.txt"))
            #expect(throws: VaultError.mountpointOccupied(package.folder.path)) {
                try engine.removeProtection(package: package, folderKey: vault.folderKey)
            }
            try FileManager.default.removeItem(at: package.folder)

            try #expect(sandbox.journal.pendingFiles().isEmpty)
            #expect(package.isComplete)
        }
    }

    /// Falscher Schlüssel: das Paket bleibt, wie es war.
    @Test func wrongKeyLeavesThePackageAlone() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let (package, vault, original) = try lockedFolder(sandbox, engine: engine)
            var generator = SystemRandomNumberGenerator()
            #expect(throws: DiskImageError.wrongPassphrase) {
                try engine.removeProtection(package: package, folderKey: .random(using: &generator))
            }
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
            #expect(try visibleNames(in: package.url) == ["data.sparsebundle", "header.json"])
            try #expect(sandbox.journal.pendingFiles().isEmpty)

            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: package.folder) == original)
            try engine.relock(package: package)
        }
    }

    @Test func refusesWithoutEnoughSpace() throws {
        try withSandbox { sandbox in
            let (package, vault, original) = try lockedFolder(sandbox, engine: sandbox.engine())
            let required = SpaceRequirement.forCopy(ofBytes: original.totalBytes)
            let tight = sandbox.engine(space: FixedSpace(available: required - 1))
            #expect(throws: VaultError.insufficientSpace(requiredBytes: required, availableBytes: required - 1)) {
                try tight.removeProtection(package: package, folderKey: vault.folderKey)
            }
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
            #expect(try visibleNames(in: package.url) == ["data.sparsebundle", "header.json"])
            #expect(!MountTable.isMountpoint(package.url.appendingPathComponent("mount")))

            try sandbox.engine(space: FixedSpace(available: required))
                .removeProtection(package: package, folderKey: vault.folderKey)
            try expectRestored(sandbox, folder: package.folder, content: original)
        }
    }

    /// Weicht die Kopie ab, bleibt das Paket und die Kopie verschwindet.
    @Test func damagedCopyIsDetectedBeforeThePackageIsDeleted() throws {
        try withSandbox { sandbox in
            let (package, vault, original) = try lockedFolder(sandbox, engine: sandbox.engine())
            // Kopiert wird Eintrag für Eintrag, das Ziel ist also der Ordner `sub` selbst.
            let tampering = TamperingRunner { destination in
                guard destination.lastPathComponent == "sub" else { return }
                try FileManager.default.removeItem(at: destination.appendingPathComponent("b.bin"))
            }
            #expect(throws: VaultError.verificationFailed(relativePath: "sub/b.bin")) {
                try sandbox.engine(images: DiskutilImageTool(runner: tampering))
                    .removeProtection(package: package, folderKey: vault.folderKey)
            }
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
            try sandbox.engine().removeProtection(package: package, folderKey: vault.folderKey)
            try expectRestored(sandbox, folder: package.folder, content: original)
        }
    }

    @Test(arguments: VaultStep.removeProtectionSequence)
    func interruptedRemovalIsRecoveredAtEveryStep(step: VaultStep) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let (package, vault, original) = try lockedFolder(sandbox, engine: engine)

            let entry = try engine.prepareRemoval(of: package)
            #expect(throws: Interrupted(step: step)) {
                try engine.runRemoval(entry, folderKey: vault.folderKey, progress: StepRecorder(failingAt: step).handle)
            }
            let journalFile = sandbox.journal.file(for: entry)
            #expect(exists(journalFile))

            let sequence = VaultStep.removeProtectionSequence
            let committed = try #require(sequence.firstIndex(of: .committed))
            let reached = try #require(sequence.firstIndex(of: step))
            if reached < committed {
                #expect(package.isComplete)
            }

            let afterRestart = sandbox.engine()
            let expected: RecoveryOutcome = reached < committed ? .rolledBack : .completed
            #expect(try afterRestart.recoverPendingOperations() == [RecoveryReport(journal: journalFile, outcome: expected)])
            try #expect(afterRestart.recoverPendingOperations().isEmpty)

            if reached < committed {
                #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
                #expect(try visibleNames(in: package.url) == ["data.sparsebundle", "header.json"])
                try afterRestart.unlock(package: package, folderKey: vault.folderKey)
                #expect(try contents(of: package.folder) == original)
                try afterRestart.relock(package: package)
            } else {
                try expectRestored(sandbox, folder: package.folder, content: original)
            }
        }
    }

    @Test func cancellingBeforeTheCommitKeepsThePackage() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let (package, vault, _) = try lockedFolder(sandbox, engine: engine)
            #expect(throws: Interrupted(step: .contentCopied)) {
                try engine.removeProtection(
                    package: package, folderKey: vault.folderKey, progress: StepRecorder(failingAt: .contentCopied).handle
                )
            }
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
            #expect(try visibleNames(in: package.url) == ["data.sparsebundle", "header.json"])
            try #expect(sandbox.journal.pendingFiles().isEmpty)
        }
    }

    @Test func cancellingAfterTheCommitStillCompletes() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let (package, vault, original) = try lockedFolder(sandbox, engine: engine)
            try engine.removeProtection(
                package: package, folderKey: vault.folderKey, progress: StepRecorder(failingAt: .published).handle
            )
            try expectRestored(sandbox, folder: package.folder, content: original)
        }
    }

    /// Ein Ordner mit eigenem Icon behält es über Sperren und Entschützen.
    @Test func folderWithItsOwnIconKeepsIt() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            try Data("icon".utf8).write(to: folder.appendingPathComponent("Icon\r"))
            try FinderInfo.setHasCustomIcon(true, at: folder)
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try engine.removeProtection(package: package, folderKey: vault.folderKey)
            #expect(FinderInfo.hasCustomIcon(at: folder))
            #expect(exists(folder.appendingPathComponent("Icon\r")))
            #expect(!exists(folder.appendingPathComponent(".VolumeIcon.icns")))
        }
    }
}

/// Regression aus dem Abnahmetest: auf einem eingehängten Volume legt macOS `.fseventsd` und
/// `.Spotlight-V100` als root an. Der Benutzer kann sie nicht lesen, und kein Vorgang darf
/// daran scheitern. Nachgestellt ohne root mit `chmod 000`.
@Suite(.serialized) struct VaultEngineUnreadableSystemItemsTests {
    /// Sperrt den Ordner. Die unlesbaren Systemordner entstehen im frisch eingehängten Image,
    /// also bevor kopiert und geprüft wird, und bleiben danach im Image.
    private func lockPlantingSystemItems(_ sandbox: Sandbox, engine: VaultEngine, folder: URL) throws -> (VaultPackage, NewVault) {
        let vault = try TestVault.shared.get()
        let mountpoint = sandbox.url(".\(folder.lastPathComponent).latchfold-locking/mount")
        let recorder = StepRecorder()
        let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { step in
            try recorder.handle(step)
            if step == .imageAttached {
                #expect(MountTable.isMountpoint(mountpoint))
                try UnreadableSystemItems.plant(in: mountpoint)
            }
        }
        #expect(recorder.steps == VaultStep.lockSequence)
        return (package, vault)
    }

    private func expectUnreadableSystemItems(in folder: URL) {
        for name in UnreadableSystemItems.names {
            #expect(exists(folder.appendingPathComponent(name)))
            #expect(throws: (any Error).self) {
                try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(name).path)
            }
        }
    }

    @Test(arguments: ToolKind.allCases)
    func lockUnlockRelockRemoveProtection(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let commands = ScriptedRunner { try ProcessCommandRunner().run($0) }
            let engine = sandbox.engine(images: kind.tool(runner: commands))
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)

            let (package, vault) = try lockPlantingSystemItems(sandbox, engine: engine, folder: folder)
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
            try #expect(visibleNames(in: sandbox.journalDirectory).isEmpty)

            // Entsperren: der Inhalt ist da, die Systemordner auch, und sie sind nicht lesbar.
            try engine.unlock(package: package, folderKey: vault.folderKey)
            expectUnreadableSystemItems(in: folder)
            #expect(try contents(of: folder) == original)
            #expect(!OpenFileScanner.scan(below: folder).hasOpenFiles)

            // Ändern und wieder sperren.
            try Data("added later".utf8).write(to: folder.appendingPathComponent("later.txt"))
            let modified = try contents(of: folder)
            try engine.relock(package: package)
            #expect(!exists(folder))
            try engine.unlock(package: package, folderKey: vault.folderKey)
            expectUnreadableSystemItems(in: folder)
            #expect(try contents(of: folder) == modified)
            try engine.relock(package: package)

            // Schutz aufheben: ein gewöhnlicher Ordner mit demselben Inhalt, ohne Reste des Volumes.
            let recorder = StepRecorder()
            try engine.removeProtection(package: package, folderKey: vault.folderKey, progress: recorder.handle)
            #expect(recorder.steps == VaultStep.removeProtectionSequence)
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026", "journal"])
            try #expect(visibleNames(in: sandbox.journalDirectory).isEmpty)
            #expect(!MountTable.isMountpoint(folder))
            #expect(try TreeManifest.scan(folder, hashing: true) == modified)
            #expect(VolumeRoot.systemNames.allSatisfy { !exists(folder.appendingPathComponent($0)) })
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("a.txt").path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(getxattr(folder.appendingPathComponent("a.txt").path, "ch.bebamu.test", nil, 0, 0, 0) == 4)

            // Aus dem Volume heraus liest `ditto` nie die Wurzel und nie einen Systemordner.
            let volumeMount = package.url.appendingPathComponent("mount").path
            let copiedOut = commands.commands
                .filter { $0.executable == "/usr/bin/ditto" }
                .compactMap(\.arguments.first)
                .filter { $0 == volumeMount || $0.hasPrefix(volumeMount + "/") }
            #expect(Set(copiedOut) == [volumeMount + "/empty", volumeMount + "/sub"])
        }
    }

    /// Kopieren aus einem Baum mit unlesbaren Systemordnern, ohne Image: nur der Inhalt kommt an.
    @Test func copyingOutLeavesSystemItemsBehind() throws {
        try withSandbox { sandbox in
            let volume = try sandbox.makeFolder("volume")
            try FileManager.default.createSymbolicLink(
                atPath: volume.appendingPathComponent("to-sub").path, withDestinationPath: "sub"
            )
            let expected = try TreeManifest.scan(volume, hashing: true)
            try FileManager.default.createDirectory(
                at: volume.appendingPathComponent(".Trashes/501"), withIntermediateDirectories: true
            )
            try Data("gone".utf8).write(to: volume.appendingPathComponent(".Trashes/501/gone.txt"))
            try Data("icon".utf8).write(to: volume.appendingPathComponent(VolumeRoot.iconFileName))
            try UnreadableSystemItems.plant(in: volume)

            let copy = sandbox.url("copy")
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
            let engine = sandbox.engine()
            try engine.copyVolumeContents(of: volume, to: copy)

            #expect(try TreeManifest.scan(copy, hashing: true) == expected)
            #expect(expected.entries["to-sub"] == .symbolicLink(destination: "sub"))
            try engine.verify(copy: copy, against: volume)
            let attributes = try FileManager.default.attributesOfItem(atPath: copy.appendingPathComponent("a.txt").path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(getxattr(copy.appendingPathComponent("a.txt").path, "ch.bebamu.test", nil, 0, 0, 0) == 4)
        }
    }

    /// Unlesbarer Inhalt des Benutzers ist dagegen ein Fehler und wird nicht still ausgelassen.
    @Test func copyingOutFailsOnUnreadableUserContent() throws {
        try withSandbox { sandbox in
            let volume = try sandbox.makeFolder("volume")
            let secret = volume.appendingPathComponent("leer.txt")
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secret.path)
            let copy = sandbox.url("copy")
            try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) { try sandbox.engine().copyVolumeContents(of: volume, to: copy) }
            #expect(throws: (any Error).self) {
                try sandbox.engine().copyVolumeContents(of: sandbox.url("missing"), to: copy)
            }
        }
    }

    /// Ein gewöhnlicher Ordner mit unlesbarem `.fseventsd`: gemeldet wird der reservierte Name,
    /// nicht ein Lesefehler, und nichts ist verändert.
    @Test func lockNamesTheReservedFolderEvenWhenItIsUnreadable() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            try UnreadableSystemItems.plant(in: folder)
            let vault = try TestVault.shared.get()
            #expect(throws: VaultError.reservedName(".Spotlight-V100")) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026"])
        }
    }

    /// Abbruch mitten im Vorgang, mit unlesbaren Systemordnern im Image: zurückgerollt wird trotzdem.
    @Test func interruptedOperationsAreRolledBack() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            let original = try contents(of: folder)
            let vault = try TestVault.shared.get()
            let lockMount = sandbox.url(".Tax 2026.latchfold-locking/mount")

            // Sperren bricht nach dem Kopieren ab.
            #expect(throws: Interrupted(step: .contentCopied)) {
                try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { step in
                    if step == .imageAttached { try UnreadableSystemItems.plant(in: lockMount) }
                    if step == .contentCopied { throw Interrupted(step: step) }
                }
            }
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026", "journal"])
            #expect(try TreeManifest.scan(folder, hashing: true) == original)
            try #expect(sandbox.journal.pendingFiles().isEmpty)

            // Entschützen bricht nach dem Kopieren ab, und der Prozess stirbt dabei.
            let (package, _) = try lockPlantingSystemItems(sandbox, engine: engine, folder: folder)
            let entry = try engine.prepareRemoval(of: package)
            #expect(throws: Interrupted(step: .contentCopied)) {
                try engine.runRemoval(
                    entry, folderKey: vault.folderKey, progress: StepRecorder(failingAt: .contentCopied).handle
                )
            }
            let journalFile = sandbox.journal.file(for: entry)
            #expect(try sandbox.engine().recoverPendingOperations() == [RecoveryReport(journal: journalFile, outcome: .rolledBack)])
            #expect(try visibleNames(in: sandbox.root) == ["Tax 2026.latchfold", "journal"])
            #expect(try visibleNames(in: package.url) == ["data.sparsebundle", "header.json"])

            try engine.removeProtection(package: package, folderKey: vault.folderKey)
            #expect(try TreeManifest.scan(folder, hashing: true) == original)
        }
    }

    /// Vorsorge: im frisch angelegten Volume ist das Protokoll von fseventsd abgeschaltet.
    @Test func lockDisablesTheEventLogOfTheVolume() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            let folder = try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(exists(folder.appendingPathComponent(".fseventsd/no_log")))
            try engine.relock(package: package)
        }
    }
}

/// Vernichten nach zu vielen Fehlversuchen: der Ordner ist danach endgültig weg.
@Suite(.serialized) struct VaultEngineDestroyTests {
    @Test func destroyRemovesALockedPackage() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            try engine.destroy(package: package)
            #expect(!exists(package.url))
            #expect(!exists(package.folder))
            #expect(throws: VaultError.notAPackage(package.url.path)) { try engine.destroy(package: package) }
        }
    }

    /// Entsperrt: das Volume wird ausgehängt, der Einhängepunkt verschwindet mit.
    @Test func destroyDetachesAnUnlockedFolder() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            try engine.destroy(package: package)
            #expect(!engine.isUnlocked(package))
            #expect(!exists(package.url))
            #expect(!exists(package.folder))
        }
    }
}

@Suite struct VaultEngineRecoveryTests {
    @Test func stepSequences() {
        #expect(VaultStep.lockSequence == [
            .prepared, .imageCreated, .imageAttached, .contentCopied, .contentVerified,
            .imageDetached, .headerWritten, .committed, .published, .sourceRemoved,
        ])
        #expect(VaultStep.removeProtectionSequence == [
            .prepared, .imageAttached, .contentCopied, .contentVerified, .imageDetached,
            .committed, .published, .sourceRemoved,
        ])
        #expect(VaultStep.allCases.map(\.rawValue).contains("committed"))
    }

    @Test func nothingPendingMeansNothingToDo() throws {
        try withSandbox { sandbox in
            try #expect(sandbox.engine().recoverPendingOperations().isEmpty)
        }
    }

    @Test func unreadableJournalIsReportedAndKept() throws {
        try withSandbox { sandbox in
            try FileManager.default.createDirectory(at: sandbox.journalDirectory, withIntermediateDirectories: true)
            let file = sandbox.journalDirectory.appendingPathComponent("broken.json")
            try Data("not json".utf8).write(to: file)
            let reports = try sandbox.engine().recoverPendingOperations()
            #expect(reports.count == 1)
            #expect(reports.first?.journal.lastPathComponent == "broken.json")
            guard case .failed(let reason) = reports.first?.outcome else {
                Issue.record("expected a failure, got \(String(describing: reports.first?.outcome))")
                return
            }
            #expect(!reason.isEmpty)
            #expect(exists(file))
        }
    }

    @Test func journalDirectoryThatCannotBeListedThrows() throws {
        try withSandbox { sandbox in
            try Data().write(to: sandbox.journalDirectory)
            #expect(throws: (any Error).self) { try sandbox.engine().recoverPendingOperations() }
        }
    }

    /// Ein Journal mit fremden Pfaden wird nicht ausgeführt, auch wenn sein Prüfwert stimmt.
    /// Nichts wird gelöscht.
    @Test func tamperedJournalDeletesNothing() throws {
        try withSandbox { sandbox in
            let precious = try sandbox.makeFolder("Precious")
            let before = try contents(of: precious)
            let honest = JournalEntry(operation: .lock, package: VaultPackage(protecting: sandbox.url("Tax 2026")))
            var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(honest)) as? [String: Any])
            json["staging"] = precious.path
            json["source"] = precious.path
            json["phase"] = "committed"
            let tampered = try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: json))
            try sandbox.journal.write(tampered)
            let file = sandbox.journal.file(for: tampered)

            let reports = try sandbox.engine().recoverPendingOperations()
            #expect(reports == [
                RecoveryReport(journal: file, outcome: .failed(String(describing: VaultError.journalInconsistent(file.path)))),
            ])
            #expect(try contents(of: precious) == before)
            #expect(exists(file))
        }
    }

    /// Geprüft vermerkt, aber weder Kopie noch Ziel sind da: das Original bleibt stehen.
    @Test func committedJournalWithoutCopyKeepsTheSource() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let before = try contents(of: folder)
            let journal = sandbox.journal
            let entry = try sandbox.verifiedLock(of: VaultPackage(protecting: folder), original: folder)
            try journal.write(entry)

            let reports = try sandbox.engine().recoverPendingOperations()
            let file = journal.file(for: entry)
            #expect(reports == [
                RecoveryReport(journal: file, outcome: .failed(String(describing: VaultError.journalInconsistent(file.path)))),
            ])
            #expect(try contents(of: folder) == before)
            #expect(exists(file))
        }
    }

    /// Ein Journal mit stimmigen Pfaden und gültigem Prüfwert, zu dem es aber nie eine Kopie
    /// gab: es nennt einen fremden Ordner als Original und einen Nachbarn als fertiges Paket.
    /// Ohne die Marke des Vorgangs und ohne lesbaren Header am Ziel wird das Original nicht
    /// gelöscht, auch nicht, wenn im Nachbarn Dateien mit den richtigen Namen liegen.
    @Test func committedJournalWithAFakePackageKeepsTheSource() throws {
        try withSandbox { sandbox in
            let victim = try sandbox.makeFolder("Documents")
            let before = try contents(of: victim)
            let fake = VaultPackage(protecting: victim)
            let journal = sandbox.journal
            let entry = try sandbox.verifiedLock(of: fake, original: victim)
            try journal.write(entry)
            let file = journal.file(for: entry)
            let refused = [
                RecoveryReport(journal: file, outcome: .failed(String(describing: VaultError.journalInconsistent(file.path)))),
            ]

            try FileManager.default.createDirectory(at: fake.image, withIntermediateDirectories: true)
            #expect(try sandbox.engine().recoverPendingOperations() == refused)
            try Data("{}".utf8).write(to: fake.header)
            #expect(try sandbox.engine().recoverPendingOperations() == refused)
            // Mit einem echten Header, aber ohne Marke.
            try fake.writeHeader(TestVault.shared.get().header)
            #expect(try sandbox.engine().recoverPendingOperations() == refused)
            // Mit der Marke, aber ohne lesbaren Header.
            try OperationMarker.set(entry.marker, on: fake.url)
            try Data("{}".utf8).write(to: fake.header)
            #expect(try sandbox.engine().recoverPendingOperations() == refused)

            #expect(try contents(of: victim) == before)
            #expect(exists(file))
        }
    }

    /// Ein vorbereiteter Vorgang, von dem noch nichts auf der Disk liegt.
    @Test func preparedJournalWithoutTracesIsDropped() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let before = try contents(of: folder)
            let journal = sandbox.journal
            let entry = JournalEntry(operation: .lock, package: VaultPackage(protecting: folder))
            try journal.write(entry)
            #expect(try sandbox.engine().recoverPendingOperations() == [
                RecoveryReport(journal: journal.file(for: entry), outcome: .rolledBack),
            ])
            #expect(try contents(of: folder) == before)
            try #expect(journal.pendingFiles().isEmpty)
        }
    }

    @Test func leftoverDirectoryRules() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let files = FileManager.default

            // Fehlt der Ordner, geschieht nichts.
            try engine.removeLeftoverDirectory(sandbox.url("missing"))

            let empty = sandbox.url("empty")
            try files.createDirectory(at: empty, withIntermediateDirectories: false)
            try engine.removeLeftoverDirectory(empty)
            #expect(!exists(empty))

            let finderOnly = sandbox.url("finder")
            try files.createDirectory(at: finderOnly, withIntermediateDirectories: false)
            try Data().write(to: finderOnly.appendingPathComponent(".DS_Store"))
            try engine.removeLeftoverDirectory(finderOnly)
            #expect(!exists(finderOnly))

            let occupied = sandbox.url("occupied")
            try files.createDirectory(at: occupied.appendingPathComponent("sub"), withIntermediateDirectories: true)
            #expect(throws: VaultError.mountpointOccupied(occupied.path)) { try engine.removeLeftoverDirectory(occupied) }
            #expect(exists(occupied.appendingPathComponent("sub")))

            let file = sandbox.url("file")
            try Data().write(to: file)
            #expect(throws: VaultError.mountpointOccupied(file.path)) { try engine.removeLeftoverDirectory(file) }
            #expect(exists(file))

            // Ein Link wird nicht verfolgt und nicht entfernt.
            let link = sandbox.url("link")
            try files.createDirectory(at: sandbox.url("target"), withIntermediateDirectories: false)
            try files.createSymbolicLink(at: link, withDestinationURL: sandbox.url("target"))
            #expect(throws: VaultError.mountpointOccupied(link.path)) { try engine.removeLeftoverDirectory(link) }
            #expect(exists(sandbox.url("target")))
        }
    }
}

/// Namen behalten ihre Bytes. Ein Umlaut lässt sich zusammengesetzt oder zerlegt schreiben,
/// APFS behält beides, und Programme wie `git` unterscheiden es. Über Sperren, Entsperren und
/// Entschützen hinweg darf kein Name seine Schreibweise wechseln, auch der des Ordners nicht.
@Suite(.serialized) struct VaultEngineExactNameTests {
    static let composed = "Gesch\u{00E4}ft 2026"
    static let decomposed = "Gescha\u{0308}ft 2026"

    /// Voraussetzung aller Tests hier: die beiden Namen sind derselbe Name in zwei Schreibweisen.
    @Test func bothSpellingsAreTheSameNameWithDifferentBytes() {
        #expect(Self.composed == Self.decomposed)
        #expect(hex(Self.composed) != hex(Self.decomposed))
    }

    @Test(arguments: [composed, decomposed], ToolKind.allCases)
    func lockUnlockAndRemoveProtectionKeepEveryName(name: String, kind: ToolKind) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine(images: kind.tool)
            let folder = try sandbox.makeFolderWithExactNames(name)
            let names = try exactNames(below: folder)
            let content = try contents(of: folder)
            let listed = AccessList.text(of: folder.appendingPathComponent("Vertr\u{00E4}ge"))
            #expect(names.count == 11 && listed != nil)
            #expect(try exactNames(in: sandbox.root) == [hex(name)])

            // Zwei Runden: was nach der ersten anders hiesse, bliebe sonst unbemerkt gleich.
            for round in 1 ... 2 {
                let vault = try TestVault.shared.get()
                let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
                #expect(try exactNames(in: sandbox.root) == [hex(name + ".latchfold"), hex("journal")], "round \(round)")

                try engine.unlock(package: package, folderKey: vault.folderKey)
                #expect(try exactNames(below: folder) == names, "round \(round)")
                #expect(try exactNames(in: sandbox.root).contains(hex(name)), "round \(round)")
                try engine.relock(package: package)

                try engine.removeProtection(package: package, folderKey: vault.folderKey)
                #expect(try exactNames(in: sandbox.root) == [hex(name), hex("journal")], "round \(round)")
                #expect(try exactNames(below: folder) == names, "round \(round)")
                #expect(try contents(of: folder) == content, "round \(round)")
                #expect(AccessList.text(of: folder.appendingPathComponent("Vertr\u{00E4}ge")) == listed, "round \(round)")
            }
        }
    }

    /// Der Ordner liegt in einem Ordner, dessen Umlaut als ein Zeichen gespeichert ist. Der
    /// Kernel führt ein eingehängtes Volume dann unter einem Pfad, der sich in seinen Bytes
    /// von dem unterscheidet, den LatchFold den Werkzeugen übergibt.
    @Test(arguments: [composed, decomposed], ToolKind.allCases)
    func worksBelowAParentOfEitherSpelling(parent: String, kind: ToolKind) throws {
        try withSandbox { sandbox in
            #expect(mkdir(sandbox.root.path + "/" + parent, 0o755) == 0)
            let engine = sandbox.engine(images: kind.tool)
            let folder = try sandbox.makeFolderWithExactNames(parent + "/" + Self.composed)
            let names = try exactNames(below: folder)
            let vault = try TestVault.shared.get()

            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try engine.unlock(package: package, folderKey: vault.folderKey)
            #expect(engine.isMounted(package) && engine.isUnlocked(package))
            #expect(try exactNames(below: folder) == names)
            try engine.relock(package: package)
            #expect(!engine.isUnlocked(package))
            try engine.removeProtection(package: package, folderKey: vault.folderKey)
            #expect(try exactNames(in: sandbox.root) == [hex(parent), hex("journal")])
            #expect(try exactNames(in: sandbox.url(parent)) == [hex(Self.composed)])
            #expect(try exactNames(below: folder) == names)
        }
    }

    /// Wird das Paket gesperrt umbenannt, gilt die Schreibweise seines neuen Namens.
    @Test func renamedPackageHandsOnItsOwnSpelling() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let locked = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            #expect(rename(locked.url.path, sandbox.root.path + "/" + Self.composed + ".latchfold") == 0)
            let renamed = try VaultPackage(url: sandbox.url(Self.composed + ".latchfold"))
            #expect(hex(renamed.exactFolderName) == hex(Self.composed))

            try engine.unlock(package: renamed, folderKey: vault.folderKey)
            #expect(try exactNames(in: sandbox.root).contains(hex(Self.composed)))
            try engine.relock(package: renamed)
            try engine.removeProtection(package: renamed, folderKey: vault.folderKey)
            #expect(try exactNames(in: sandbox.root) == [hex(Self.composed), hex("journal")])
        }
    }

    /// Ändert sich der Ordner während des Sperrens, kehrt er an seinen Ort zurück, unter
    /// seinem Namen in der alten Schreibweise.
    @Test(arguments: [composed, decomposed])
    func rolledBackFolderKeepsItsName(name: String) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolderWithExactNames(name)
            let names = try exactNames(below: folder)
            let vault = try TestVault.shared.get()
            #expect(throws: VaultError.sourceChanged) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { reached in
                    guard reached == .headerWritten else { return }
                    #expect(chmod(folder.path + "/Vertr\u{00E4}ge/Geb\u{00FC}hren.txt", 0o600) == 0)
                }
            }
            #expect(try exactNames(in: sandbox.root) == [hex(name), hex("journal")])
            #expect(try exactNames(below: folder) == names)
        }
    }

    /// Ein Eintrag, der während des Sperrens nur die Schreibweise seines Namens wechselt, ist
    /// umbenannt: die Kopie führt den alten Namen, also bleibt der Ordner.
    @Test func changedSpellingDuringTheLockKeepsTheFolder() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolderWithExactNames(Self.composed)
            let vault = try TestVault.shared.get()
            #expect(throws: VaultError.sourceChanged) {
                try sandbox.engine().lock(folder: folder, header: vault.header, folderKey: vault.folderKey) { reached in
                    guard reached == .headerWritten else { return }
                    #expect(rename(folder.path + "/\u{00FC}bersicht.html", folder.path + "/u\u{0308}bersicht.html") == 0)
                }
            }
            #expect(try exactNames(below: folder).contains(hex("u\u{0308}bersicht.html")))
        }
    }

    /// Nach einem Absturz kommt die Schreibweise aus dem Journal: das Paket trägt sie, und
    /// ein unterbrochenes Entschützen gibt sie dem Ordner zurück.
    @Test(arguments: [composed, decomposed])
    func recoveryKeepsTheName(name: String) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolderWithExactNames(name)
            let names = try exactNames(below: folder)
            let vault = try TestVault.shared.get()
            let plan = try engine.prepareLock(of: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(hex(plan.entry.folderName) == hex(name))
            #expect(throws: Interrupted(step: .committed)) {
                try engine.runLock(
                    plan, header: vault.header, folderKey: vault.folderKey,
                    progress: StepRecorder(failingAt: .committed).handle
                )
            }
            #expect(try sandbox.engine().recoverPendingOperations().map(\.outcome) == [.completed])
            #expect(try exactNames(in: sandbox.root) == [hex(name + ".latchfold"), hex("journal")])

            let package = try VaultPackage(url: sandbox.url(name + ".latchfold"))
            let entry = try engine.prepareRemoval(of: package)
            #expect(hex(entry.folderName) == hex(name))
            #expect(throws: Interrupted(step: .committed)) {
                try engine.runRemoval(entry, folderKey: vault.folderKey, progress: StepRecorder(failingAt: .committed).handle)
            }
            #expect(try sandbox.engine().recoverPendingOperations().map(\.outcome) == [.completed])
            #expect(try exactNames(in: sandbox.root) == [hex(name), hex("journal")])
            #expect(try exactNames(below: folder) == names)
        }
    }
}
