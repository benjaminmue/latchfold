import CryptoKit
import Foundation
import LatchFoldCore
import ImageIO
import Testing
@testable import LatchFoldEngine

@Suite struct TreeManifestTests {
    @Test func listsEveryEntryWithItsKind() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let manifest = try TreeManifest.scan(folder, hashing: true)
            #expect(Set(manifest.entries.keys) == [
                "a.txt", "sub", "sub/b.bin", "sub/deep", "sub/deep/c.txt", "empty",
                "\u{00DC}ber uns.txt", ".hidden", "leer.txt", "link",
            ])
            #expect(manifest.entries["sub"] == .directory)
            #expect(manifest.entries["empty"] == .directory)
            #expect(manifest.entries["link"] == .symbolicLink(destination: "a.txt"))
            #expect(manifest.entries["leer.txt"] == .file(size: 0, digest: Data(SHA256.hash(data: Data()))))
            #expect(manifest.entries["sub/deep/c.txt"] == .file(size: 4, digest: Data(SHA256.hash(data: Data("deep".utf8)))))
            #expect(manifest.fileCount == 6)
            #expect(manifest.totalBytes == Int64(7 + Sandbox.marker.utf8.count + 200_000 + 4 + 6 + 6))
        }
    }

    @Test func withoutHashingOnlySizesAreRecorded() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let counted = try TreeManifest.scan(folder, hashing: false)
            let hashed = try TreeManifest.scan(folder, hashing: true)
            #expect(counted.entries["sub/b.bin"] == .file(size: 200_000, digest: nil))
            #expect(counted.fileCount == hashed.fileCount)
            #expect(counted.totalBytes == hashed.totalBytes)
            #expect(counted != hashed)
        }
    }

    @Test func emptyFolderHasNoEntries() throws {
        try withSandbox { sandbox in
            let manifest = try TreeManifest.scan(sandbox.root, hashing: true)
            #expect(manifest.entries.isEmpty)
            #expect(manifest.fileCount == 0)
            #expect(manifest.totalBytes == 0)
        }
    }

    /// Ausgelassen wird nur direkt unter der Wurzel, dort aber samt Inhalt.
    @Test func ignoresNamesAtTheRootOnly() throws {
        try withSandbox { sandbox in
            let files = FileManager.default
            try files.createDirectory(at: sandbox.url(".Trashes/501"), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: sandbox.url(".Trashes/501/gone.txt"))
            try files.createDirectory(at: sandbox.url("keep/.Trashes"), withIntermediateDirectories: true)
            let manifest = try TreeManifest.scan(sandbox.root, hashing: false, ignoring: [".Trashes"])
            #expect(Set(manifest.entries.keys) == ["keep", "keep/.Trashes"])
        }
    }

    /// Regression: auf einem Volume sind `.fseventsd` und `.Spotlight-V100` nicht lesbar. Was
    /// ausgelassen wird, darf deshalb gar nicht erst geöffnet werden.
    @Test(arguments: [false, true])
    func ignoredNamesAreNeverOpened(hashing: Bool) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let expected = try TreeManifest.scan(folder, hashing: hashing)
            try UnreadableSystemItems.plant(in: folder)
            #expect(try TreeManifest.scan(folder, hashing: hashing, ignoring: VolumeRoot.systemNames) == expected)
        }
    }

    /// Unlesbares, das nicht ausgelassen wird, bleibt ein Fehler: an der Wurzel und weiter unten.
    @Test func unreadableFoldersThatAreNotIgnoredThrow() throws {
        try withSandbox { sandbox in
            let top = try sandbox.makeFolder("top")
            try UnreadableSystemItems.plant(in: top)
            #expect(throws: (any Error).self) { try TreeManifest.scan(top, hashing: false) }
            #expect(throws: (any Error).self) { try TreeManifest.scan(top, hashing: false, ignoring: [".fseventsd"]) }

            let deep = try sandbox.makeFolder("deep")
            try UnreadableSystemItems.plant(in: deep.appendingPathComponent("sub"))
            #expect(throws: (any Error).self) {
                try TreeManifest.scan(deep, hashing: false, ignoring: VolumeRoot.systemNames)
            }
        }
    }

    /// Ein Link auf einen Ordner zählt als Link. Was dahinter liegt, gehört nicht zum Baum.
    @Test func doesNotFollowSymbolicLinks() throws {
        try withSandbox { sandbox in
            let outside = sandbox.url("outside")
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: outside.appendingPathComponent("secret.txt"))
            let folder = sandbox.url("folder")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("out"), withDestinationURL: outside)
            let manifest = try TreeManifest.scan(folder, hashing: true)
            #expect(manifest.entries == ["out": .symbolicLink(destination: outside.path)])
        }
    }

    @Test func specialFilesAreListedAsOther() throws {
        try withSandbox { sandbox in
            #expect(mkfifo(sandbox.url("pipe").path, 0o600) == 0)
            try #expect(TreeManifest.scan(sandbox.root, hashing: true).entries == ["pipe": .other])
        }
    }

    @Test func missingRootThrows() throws {
        try withSandbox { sandbox in
            #expect(throws: (any Error).self) { try TreeManifest.scan(sandbox.url("missing"), hashing: false) }
        }
    }

    @Test func unreadableFileThrowsWhenHashing() throws {
        try withSandbox { sandbox in
            let file = sandbox.url("locked.txt")
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
            #expect(throws: (any Error).self) { try TreeManifest.scan(sandbox.root, hashing: true) }
            #expect(try TreeManifest.scan(sandbox.root, hashing: false).fileCount == 1)
        }
    }

    @Test func digestMatchesKnownValue() throws {
        try withSandbox { sandbox in
            let file = sandbox.url("abc.txt")
            try Data("abc".utf8).write(to: file)
            let hex = try TreeManifest.digest(of: file).map { String(format: "%02x", $0) }.joined()
            #expect(hex == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        }
    }

    /// Grösser als ein Lesestück, damit die Schleife mehrmals läuft.
    @Test func digestOfLargeFileMatchesOneShotHash() throws {
        try withSandbox { sandbox in
            let content = Data((0 ..< 2_500_000).map { UInt8(truncatingIfNeeded: $0) })
            let file = sandbox.url("large.bin")
            try content.write(to: file)
            #expect(try TreeManifest.digest(of: file) == Data(SHA256.hash(data: content)))
        }
    }

    @Test func firstDifferenceNamesMissingExtraAndChangedEntries() {
        let digest = Data([1])
        let base = TreeManifest(entries: ["a": .file(size: 1, digest: digest), "b": .directory, "c": .other])
        #expect(base.firstDifference(from: base) == nil)

        let missing = TreeManifest(entries: ["a": .file(size: 1, digest: digest), "c": .other])
        #expect(base.firstDifference(from: missing) == "b")
        #expect(missing.firstDifference(from: base) == "b")

        let sameSizeOtherContent = TreeManifest(entries: ["a": .file(size: 1, digest: Data([2])), "b": .directory, "c": .other])
        #expect(base.firstDifference(from: sameSizeOtherContent) == "a")

        let otherKind = TreeManifest(entries: ["a": .file(size: 1, digest: digest), "b": .symbolicLink(destination: "a"), "c": .other])
        #expect(base.firstDifference(from: otherKind) == "b")

        let twoChanges = TreeManifest(entries: ["a": .directory, "b": .other, "c": .other])
        #expect(base.firstDifference(from: twoChanges) == "a")
    }
}

@Suite struct MountTableTests {
    @Test func ordinaryFoldersAreNoMountpoints() throws {
        try withSandbox { sandbox in
            #expect(!MountTable.isMountpoint(sandbox.root))
            #expect(!MountTable.isMountpoint(sandbox.url("missing")))
        }
    }

    @Test func recognizesMountedVolumes() {
        #expect(MountTable.isMountpoint(URL(fileURLWithPath: "/")))
        #expect(MountTable.isMountpoint(URL(fileURLWithPath: "/System/Volumes/Data")))
        #expect(!MountTable.isMountpoint(URL(fileURLWithPath: "/usr")))
    }
}

@Suite struct FinderInfoTests {
    private func attribute(of url: URL) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0xFF, count: 64)
        let count = getxattr(url.path, FinderInfo.attributeName, &bytes, bytes.count, 0, 0)
        return count < 0 ? nil : Array(bytes.prefix(count))
    }

    @Test func constants() {
        #expect(FinderInfo.attributeName == "com.apple.FinderInfo")
        #expect(FinderInfo.length == 32)
    }

    @Test func setsAndClearsTheCustomIconFlag() throws {
        try withSandbox { sandbox in
            #expect(!FinderInfo.hasCustomIcon(at: sandbox.root))
            #expect(attribute(of: sandbox.root) == nil)

            try FinderInfo.setHasCustomIcon(true, at: sandbox.root)
            #expect(FinderInfo.hasCustomIcon(at: sandbox.root))
            var expected = [UInt8](repeating: 0, count: 32)
            expected[8] = 0x04
            #expect(attribute(of: sandbox.root) == expected)

            // Ohne weitere Information fällt das Attribut wieder ganz weg.
            try FinderInfo.setHasCustomIcon(false, at: sandbox.root)
            #expect(!FinderInfo.hasCustomIcon(at: sandbox.root))
            #expect(attribute(of: sandbox.root) == nil)
        }
    }

    @Test func clearingWithoutAttributeIsHarmless() throws {
        try withSandbox { sandbox in
            try FinderInfo.setHasCustomIcon(false, at: sandbox.root)
            #expect(attribute(of: sandbox.root) == nil)
        }
    }

    @Test func keepsOtherFinderInformation() throws {
        try withSandbox { sandbox in
            var existing = [UInt8](repeating: 0, count: 32)
            existing[8] = 0x40
            existing[9] = 0x02
            #expect(setxattr(sandbox.root.path, FinderInfo.attributeName, existing, existing.count, 0, 0) == 0)

            try FinderInfo.setHasCustomIcon(true, at: sandbox.root)
            existing[8] = 0x44
            #expect(attribute(of: sandbox.root) == existing)

            try FinderInfo.setHasCustomIcon(false, at: sandbox.root)
            existing[8] = 0x40
            #expect(attribute(of: sandbox.root) == existing)
        }
    }

    @Test func missingFolderIsReported() throws {
        try withSandbox { sandbox in
            #expect(throws: POSIXError.self) { try FinderInfo.setHasCustomIcon(true, at: sandbox.url("missing")) }
            #expect(throws: POSIXError.self) { try FinderInfo.setHasCustomIcon(false, at: sandbox.url("missing")) }
            #expect(!FinderInfo.hasCustomIcon(at: sandbox.url("missing")))
        }
    }
}

@Suite struct VolumeRootTests {
    @Test func namesThatBelongToTheVolume() {
        #expect(VolumeRoot.iconFileName == ".VolumeIcon.icns")
        #expect(VolumeRoot.systemNames == [
            ".VolumeIcon.icns", ".fseventsd", ".Spotlight-V100", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100",
        ])
    }

    @Test func installsTheIconAndMarksTheFolder() throws {
        try withSandbox { sandbox in
            let icon = sandbox.url("source.icns")
            try Data("icon-1".utf8).write(to: icon)
            let root = sandbox.url("root")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

            try VolumeRoot.installIcon(icon, at: root)
            #expect(try Data(contentsOf: root.appendingPathComponent(".VolumeIcon.icns")) == Data("icon-1".utf8))
            #expect(FinderInfo.hasCustomIcon(at: root))

            // Ein zweites Mal ersetzt das vorhandene Icon.
            try Data("icon-2".utf8).write(to: icon)
            try VolumeRoot.installIcon(icon, at: root)
            #expect(try Data(contentsOf: root.appendingPathComponent(".VolumeIcon.icns")) == Data("icon-2".utf8))
        }
    }

    /// Das Ordner-Icon des Systems landet ohne seine grössten Bilder im Volume.
    @Test func systemIconIsInstalledWithoutItsLargestImages() throws {
        try withSandbox { sandbox in
            try VolumeRoot.installIcon(VaultEngine.systemFolderIcon, at: sandbox.root)
            let installed = sandbox.url(".VolumeIcon.icns")
            let source = try #require(CGImageSourceCreateWithURL(installed as CFURL, nil))
            let widths = (0 ..< CGImageSourceGetCount(source)).compactMap {
                CGImageSourceCreateImageAtIndex(source, $0, nil)?.width
            }
            #expect(widths.max() == VolumeRoot.iconMaxPixels && widths.count > 1)
            let size = { (url: URL) in try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0 }
            #expect(try size(installed) > 0 && size(installed) < size(VaultEngine.systemFolderIcon) / 2)
            #expect(FinderInfo.hasCustomIcon(at: sandbox.root))
        }
    }

    @Test func missingIconIsReported() throws {
        try withSandbox { sandbox in
            #expect(throws: (any Error).self) { try VolumeRoot.installIcon(sandbox.url("missing.icns"), at: sandbox.root) }
            #expect(!FinderInfo.hasCustomIcon(at: sandbox.root))
        }
    }

    @Test func theSystemFolderIconExists() {
        #expect(exists(VaultEngine.systemFolderIcon))
        #expect(VaultEngine.systemFolderIcon.pathExtension == "icns")
    }

    @Test func stripsWhatBelongsToTheVolume() throws {
        try withSandbox { sandbox in
            let files = FileManager.default
            for name in VolumeRoot.systemNames.subtracting([VolumeRoot.iconFileName]) {
                try files.createDirectory(at: sandbox.url(name).appendingPathComponent("x"), withIntermediateDirectories: true)
            }
            try Data("icon".utf8).write(to: sandbox.url(VolumeRoot.iconFileName))
            try FinderInfo.setHasCustomIcon(true, at: sandbox.root)
            try Data("keep".utf8).write(to: sandbox.url("keep.txt"))
            try files.createDirectory(at: sandbox.url("sub/.Trashes"), withIntermediateDirectories: true)

            try VolumeRoot.stripSystemItems(from: sandbox.root)
            #expect(try Set(files.subpathsOfDirectory(atPath: sandbox.root.path)) == ["keep.txt", "sub", "sub/.Trashes"])
            #expect(!FinderInfo.hasCustomIcon(at: sandbox.root))
        }
    }

    @Test func findsReservedNamesWithoutOpeningThem() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            #expect(try VolumeRoot.firstSystemName(in: folder) == nil)
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent("sub/.Trashes"), withIntermediateDirectories: true
            )
            #expect(try VolumeRoot.firstSystemName(in: folder) == nil)
            try UnreadableSystemItems.plant(in: folder)
            #expect(try VolumeRoot.firstSystemName(in: folder) == ".Spotlight-V100")
            #expect(throws: (any Error).self) { try VolumeRoot.firstSystemName(in: sandbox.url("missing")) }
        }
    }

    @Test func disablingTheEventLogWritesTheSwitchFile() throws {
        try withSandbox { sandbox in
            let switchFile = sandbox.url(".fseventsd/no_log")
            VolumeRoot.disableEventLog(at: sandbox.root)
            #expect(exists(switchFile))
            // Ein zweites Mal ändert nichts.
            VolumeRoot.disableEventLog(at: sandbox.root)
            let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.url(".fseventsd").path)
            #expect(names == ["no_log"])
        }
    }

    /// War der Dienst schneller, gehört der Ordner root. Das Abschalten gibt dann still auf.
    @Test func disablingTheEventLogGivesUpOnAnUnreadableFolder() throws {
        try withSandbox { sandbox in
            try UnreadableSystemItems.plant(in: sandbox.root)
            VolumeRoot.disableEventLog(at: sandbox.root)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sandbox.url(".fseventsd").path)
            #expect(!exists(sandbox.url(".fseventsd/no_log")))
        }
    }

    /// Bringt der Ordner ein eigenes Icon mit, bleibt seine Marke stehen.
    @Test func keepsTheFlagOfAFolderWithItsOwnIcon() throws {
        try withSandbox { sandbox in
            try Data().write(to: sandbox.url("Icon\r"))
            try FinderInfo.setHasCustomIcon(true, at: sandbox.root)
            try VolumeRoot.stripSystemItems(from: sandbox.root)
            #expect(FinderInfo.hasCustomIcon(at: sandbox.root))
            #expect(exists(sandbox.url("Icon\r")))
        }
    }

    @Test func strippingACleanFolderChangesNothing() throws {
        try withSandbox { sandbox in
            try sandbox.makeFolder("plain")
            let before = try contents(of: sandbox.url("plain"))
            try VolumeRoot.stripSystemItems(from: sandbox.url("plain"))
            #expect(try contents(of: sandbox.url("plain")) == before)
        }
    }
}

@Suite struct VolumeSpaceTests {
    @Test func systemReportsPlausibleNumbers() throws {
        let space = try SystemVolumeSpace().space(at: FileManager.default.temporaryDirectory)
        #expect(space.availableBytes > 0)
        #expect(space.totalBytes >= space.availableBytes)
    }

    @Test func missingPathThrows() {
        #expect(throws: (any Error).self) {
            try SystemVolumeSpace().space(at: URL(fileURLWithPath: "/nonexistent/latchfold"))
        }
    }

    @Test func valueKeepsItsNumbers() {
        let space = VolumeSpace(availableBytes: 5, totalBytes: 9)
        #expect(space.availableBytes == 5)
        #expect(space.totalBytes == 9)
        #expect(space == VolumeSpace(availableBytes: 5, totalBytes: 9))
    }

    @Test(arguments: [(0, 0), (9, 9), (10, 11), (1_000, 1_100), (1_000_000_000, 1_100_000_000)])
    func copyNeedsTenPercentReserve(content: Int64, expected: Int64) {
        #expect(SpaceRequirement.forCopy(ofBytes: content) == expected)
    }

    @Test func imageNeedsItsOwnOverheadOnTop() {
        #expect(SpaceRequirement.imageOverheadBytes == 67_108_864)
        #expect(SpaceRequirement.forImage(holdingBytes: 0) == 67_108_864)
        #expect(SpaceRequirement.forImage(holdingBytes: 1_000) == 1_100 + 67_108_864)
    }

    /// Das Image fasst so viel wie die Disk, mindestens aber seinen Inhalt.
    /// Klein anfangen: doppelter Bedarf, mindestens 16 GiB, höchstens die Disk, nie unter dem Bedarf.
    @Test func imageCapacityStartsSmall() {
        let large = VolumeSpace(availableBytes: 1 << 39, totalBytes: 1 << 40)
        let small = VolumeSpace(availableBytes: 0, totalBytes: 1_000)
        let overhead = SpaceRequirement.imageOverheadBytes
        #expect(SpaceRequirement.minimumImageCapacityBytes == 16 << 30)
        #expect(SpaceRequirement.imageCapacity(holdingBytes: 0, on: large) == 16 << 30)
        #expect(SpaceRequirement.imageCapacity(holdingBytes: 100 << 30, on: large) == 2 * ((110 << 30) + overhead))
        #expect(SpaceRequirement.imageCapacity(holdingBytes: 800 << 30, on: large) == 1 << 40)
        #expect(SpaceRequirement.imageCapacity(holdingBytes: 2_000, on: small) == 2_200 + overhead)
    }

    /// Mehr als halb voll verdoppelt, bis zur Grösse der Disk.
    @Test func imageGrowsWhenMoreThanHalfFull() {
        let host = VolumeSpace(availableBytes: 0, totalBytes: 100)
        #expect(SpaceRequirement.grownCapacity(of: VolumeSpace(availableBytes: 20, totalBytes: 40), on: host) == nil)
        #expect(SpaceRequirement.grownCapacity(of: VolumeSpace(availableBytes: 19, totalBytes: 40), on: host) == 80)
        #expect(SpaceRequirement.grownCapacity(of: VolumeSpace(availableBytes: 1, totalBytes: 60), on: host) == 100)
        #expect(SpaceRequirement.grownCapacity(of: VolumeSpace(availableBytes: 1, totalBytes: 100), on: host) == nil)
    }

    @Test func requirementBoundary() throws {
        let volume = VolumeSpace(availableBytes: 100, totalBytes: 1_000)
        try SpaceRequirement.require(100, on: volume)
        try SpaceRequirement.require(0, on: volume)
        #expect(throws: VaultError.insufficientSpace(requiredBytes: 101, availableBytes: 100)) {
            try SpaceRequirement.require(101, on: volume)
        }
    }
}

@Suite struct TreeManifestViewMetadataTests {
    /// Nur Dateien namens `.DS_Store` fallen weg, an jeder Stelle des Baums.
    @Test func leavesOutOnlyFilesNamedLikeFinderViewMetadata() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let before = try TreeManifest.scan(folder, hashing: true)
            #expect(before.withoutViewMetadata == before)
            try Data("view".utf8).write(to: folder.appendingPathComponent(".DS_Store"))
            try Data("view".utf8).write(to: folder.appendingPathComponent("sub/deep/.DS_Store"))
            let withStores = try TreeManifest.scan(folder, hashing: true)
            #expect(withStores != before && withStores.withoutViewMetadata == before)

            try FileManager.default.createDirectory(at: folder.appendingPathComponent("empty/.DS_Store"), withIntermediateDirectories: false)
            try Data("x".utf8).write(to: folder.appendingPathComponent("empty/.DS_Store/x.txt"))
            try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("sub/.DS_Store").path, withDestinationPath: "b.bin")
            let odd = try TreeManifest.scan(folder, hashing: true).withoutViewMetadata
            #expect(Set(odd.entries.keys).subtracting(before.entries.keys) == ["empty/.DS_Store", "empty/.DS_Store/x.txt", "sub/.DS_Store"])
        }
    }
}

@Suite struct TreeFingerprintTests {
    @Test func unchangedTreeHasTheSameValue() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let first = try TreeFingerprint.scan(folder)
            #expect(first.digest.count == 32)
            // Lesen ändert nichts: weder ein Verzeichnis mit Inhalt noch das Kopieren.
            _ = try TreeManifest.scan(folder, hashing: true)
            try FileManager.default.copyItem(at: folder, to: sandbox.url("copy"))
            #expect(try TreeFingerprint.scan(folder) == first)
            // Eine Kopie hat andere Dateinummern und Zeiten und ist deshalb nicht dasselbe.
            #expect(try TreeFingerprint.scan(sandbox.url("copy")) != first)
        }
    }

    /// Die Wurzel zählt nicht mit: der Ordner darf umbenannt werden.
    @Test func renamingTheRootKeepsTheValue() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let first = try TreeFingerprint.scan(folder)
            try FileManager.default.moveItem(at: folder, to: sandbox.url(".moved aside"))
            #expect(try TreeFingerprint.scan(sandbox.url(".moved aside")) == first)
        }
    }

    @Test(arguments: SourceChange.allCases)
    func everyChangeGivesAnotherValue(change: SourceChange) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let first = try TreeFingerprint.scan(folder)
            try change.apply(to: folder)
            #expect(try TreeFingerprint.scan(folder) != first)
        }
    }

    /// Ein leerer Ordner hat einen Wert, und er ist ein anderer als der eines gefüllten.
    @Test func emptyFolder() throws {
        try withSandbox { sandbox in
            try FileManager.default.createDirectory(at: sandbox.url("empty"), withIntermediateDirectories: false)
            let empty = try TreeFingerprint.scan(sandbox.url("empty"))
            #expect(empty.entries.isEmpty)
            #expect(try TreeFingerprint.scan(sandbox.makeFolder()) != empty)
        }
    }

    /// Finders `.DS_Store` zählt nicht, an keiner Stelle des Baums: weder angelegt noch
    /// überschrieben, ersetzt oder gelöscht. Finder schreibt sie, sobald ein Fenster offen ist.
    @Test func finderViewMetadataDoesNotCount() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let first = try TreeFingerprint.scan(folder)
            let stores = [".DS_Store", "sub/.DS_Store", "sub/deep/.DS_Store", "empty/.DS_Store"]
                .map { folder.appendingPathComponent($0) }
            for store in stores {
                try Data("view".utf8).write(to: store)
            }
            #expect(try TreeFingerprint.scan(folder) == first)
            let handle = try FileHandle(forWritingTo: stores[0])
            try handle.write(contentsOf: Data("another view".utf8))
            try handle.close()
            try Data("replaced".utf8).write(to: stores[1], options: .atomic)
            #expect(try TreeFingerprint.scan(folder) == first)
            for store in stores {
                try FileManager.default.removeItem(at: store)
            }
            #expect(try TreeFingerprint.scan(folder) == first)
        }
    }

    /// Nur die Datei dieses Namens ist ausgenommen. Ein Ordner oder ein Link, der so heisst,
    /// ist keine Ansicht von Finder und zählt wie alles andere, mit allem darin.
    @Test func onlyAFileNamedLikeFinderViewMetadataIsLeftOut() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let first = try TreeFingerprint.scan(folder)
            let directory = folder.appendingPathComponent("sub/.DS_Store")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let withDirectory = try TreeFingerprint.scan(folder)
            #expect(withDirectory != first)
            try Data("hidden here".utf8).write(to: directory.appendingPathComponent("data.txt"))
            #expect(try TreeFingerprint.scan(folder) != withDirectory)
            try FileManager.default.removeItem(at: directory)
            #expect(try TreeFingerprint.scan(folder) == first)
            try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent(".DS_Store").path, withDestinationPath: "a.txt")
            #expect(try TreeFingerprint.scan(folder) != first)
        }
    }

    /// Ein erweitertes Attribut an einem Unterordner, etwa ein Etikett aus Finder, zählt: mit
    /// Namen, Wert und Länge.
    @Test func attributesOfFoldersCount() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let sub = folder.appendingPathComponent("sub").path
            var seen = [try TreeFingerprint.scan(folder)]
            for (name, value) in [("ch.bebamu.one", "a"), ("ch.bebamu.one", "b"), ("ch.bebamu.one", ""), ("ch.bebamu.two", "")] {
                let bytes = Array(value.utf8)
                #expect(setxattr(sub, name, bytes, bytes.count, 0, 0) == 0)
                let next = try TreeFingerprint.scan(folder)
                #expect(!seen.contains(next), "\(name)=\(value)")
                seen.append(next)
            }
            #expect(removexattr(sub, "ch.bebamu.one", 0) == 0 && removexattr(sub, "ch.bebamu.two", 0) == 0)
            #expect(try TreeFingerprint.scan(folder) == seen[0])
        }
    }

    /// `covers`: was noch da ist, steht genau so im vermerkten Zustand. Fehlen darf etwas,
    /// dazukommen oder sich ändern darf nichts, und es muss derselbe Ordner sein.
    @Test func coversWhatIsLeftOfTheSameFolder() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let recorded = try TreeFingerprint.scan(folder)
            #expect(recorded.covers(recorded))

            try FileManager.default.removeItem(at: folder.appendingPathComponent("sub"))
            try FileManager.default.removeItem(at: folder.appendingPathComponent("leer.txt"))
            let partial = try TreeFingerprint.scan(folder)
            #expect(partial != recorded && recorded.covers(partial) && !partial.covers(recorded))

            try FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let other = try TreeFingerprint.scan(folder)
            #expect(other.entries.isEmpty && !recorded.covers(other))
        }
    }

    @Test(arguments: SourceChange.allCases)
    func changedTreeIsNotCovered(change: SourceChange) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let recorded = try TreeFingerprint.scan(folder)
            try change.apply(to: folder)
            // Nur was verschwindet, sieht aus wie ein unterbrochenes Löschen.
            #expect(try recorded.covers(TreeFingerprint.scan(folder)) == (change == .delete))
        }
    }

    /// Die Ablage hat eine feste Form und führt zum selben Wert zurück.
    @Test func encodingRoundTrip() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let fingerprint = try TreeFingerprint.scan(folder)
            let encoded = fingerprint.encoded
            #expect(encoded.count == 6 + 16 + 32 + 32 * fingerprint.entries.count)
            #expect(fingerprint.entries.count == 10)
            #expect(TreeFingerprint(encoded: encoded) == fingerprint)
            #expect(try TreeFingerprint.scan(folder).encoded == encoded)
            #expect(fingerprint.digest == Data(SHA256.hash(data: encoded)))

            try FileManager.default.createDirectory(at: sandbox.url("empty"), withIntermediateDirectories: false)
            let empty = try TreeFingerprint.scan(sandbox.url("empty"))
            #expect(empty.encoded.count == 54 && TreeFingerprint(encoded: empty.encoded) == empty)

            var otherMagic = encoded
            otherMagic[0] ^= 1
            for damaged in [Data(), Data(encoded.prefix(21)), Data(encoded.prefix(53)), Data("LFTF1\n".utf8) + encoded.dropFirst(6), Data(encoded.dropLast()), encoded + Data([0]), otherMagic] {
                #expect(TreeFingerprint(encoded: damaged) == nil, "\(damaged.count) bytes")
            }
        }
    }

    /// Ein Ordner, dessen Attribute sich nicht lesen lassen, hat keinen Wert.
    @Test func unreadableEntryThrows() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.appendingPathComponent("sub").path)
            #expect(throws: (any Error).self) { try TreeFingerprint.scan(folder) }
        }
    }

    /// Nur ein echter Ordner hat einen Wert. Einem Link wird auch an der Wurzel nicht gefolgt.
    @Test func rootMustBeARealFolder() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            try FileManager.default.createSymbolicLink(at: sandbox.url("alias"), withDestinationURL: folder)
            try Data().write(to: sandbox.url("file"))
            for name in ["alias", "file", "missing"] {
                #expect(throws: (any Error).self, "\(name)") { try TreeFingerprint.scan(sandbox.url(name)) }
            }
        }
    }
}

@Suite struct TreeFingerprintAccessListTests {
    /// Die Zugriffsliste jedes Eintrags zählt, an Ordnern wie an Dateien: angelegt, erweitert
    /// und entfernt. An Zeiten und Grösse eines Ordners ist davon nichts zu sehen.
    @Test(arguments: ["sub", "empty", "a.txt", "sub/b.bin"])
    func accessListOfEveryEntryCounts(path: String) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let entry = folder.appendingPathComponent(path)
            var seen = [try TreeFingerprint.scan(folder)]
            #expect(AccessList.text(of: entry) == nil)
            try AccessList.add(AccessList.read, to: entry)
            seen.append(try TreeFingerprint.scan(folder))
            try AccessList.add(AccessList.readAttributes, to: entry)
            seen.append(try TreeFingerprint.scan(folder))
            #expect(Set(seen.map(\.digest)).count == 3)
            // Dieselbe Liste ergibt denselben Wert, und keiner deckt einen anderen.
            #expect(try TreeFingerprint.scan(folder) == seen[2])
            #expect(!seen[0].covers(seen[1]) && !seen[1].covers(seen[2]) && !seen[2].covers(seen[0]))
            try AccessList.remove(from: entry)
            let removed = try TreeFingerprint.scan(folder)
            #expect(!seen[2].covers(removed))
            // Für einen Ordner ist danach alles wie zu Beginn. Bei einer Datei hat sich die
            // Änderungszeit ihrer Metadaten bewegt.
            #expect((removed == seen[0]) == (path == "sub" || path == "empty"))
        }
    }

    /// Ein symbolischer Link hat keine eigene Liste, und der seines Ziels wird nicht gefolgt.
    @Test func accessListOfALinkTargetDoesNotCountForTheLink() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let outside = sandbox.url("outside.txt")
            try Data("outside".utf8).write(to: outside)
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("away"), withDestinationURL: outside)
            let first = try TreeFingerprint.scan(folder)
            try AccessList.add(AccessList.read, to: outside)
            #expect(try TreeFingerprint.scan(folder) == first)
        }
    }

    /// Eine Datei namens `.DS_Store`, die grösser ist als alles, was Finder schreibt, zählt
    /// wie jede andere: im Zustand und beim Vergleich der Kopie.
    @Test func largeFileNamedLikeFinderViewMetadataCounts() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let store = folder.appendingPathComponent("sub/.DS_Store")
            let limit = Int(TreeFingerprint.viewMetadataMaximumBytes)
            #expect(limit == 1 << 20)
            let first = try TreeFingerprint.scan(folder)
            let before = try TreeManifest.scan(folder, hashing: true)

            try Data(count: limit).write(to: store)
            #expect(try TreeFingerprint.scan(folder) == first)
            #expect(try TreeManifest.scan(folder, hashing: true).withoutViewMetadata == before)

            try Data(count: limit + 1).write(to: store)
            let large = try TreeFingerprint.scan(folder)
            #expect(large != first && !first.covers(large))
            let manifest = try TreeManifest.scan(folder, hashing: true)
            #expect(manifest.withoutViewMetadata == manifest && manifest != before)
            try Data(repeating: 1, count: limit + 1).write(to: store)
            #expect(try TreeFingerprint.scan(folder) != large)
        }
    }
}

@Suite struct ExactNameTests {
    private let composed = "Vertr\u{00E4}ge"
    private let decomposed = "Vertra\u{0308}ge"

    /// `URL` zerlegt jeden Umlaut. Darauf beruht, dass die Schreibweise eigens geführt wird.
    @Test func urlsDecomposeNames() {
        #expect(hex(URL(fileURLWithPath: "/tmp/" + composed).lastPathComponent) == hex(decomposed))
    }

    @Test func readsTheSpellingOnDisk() throws {
        try withSandbox { sandbox in
            #expect(mkdir(sandbox.root.path + "/" + composed, 0o755) == 0)
            #expect(mkdir(sandbox.root.path + "/Pla\u{0308}ne", 0o755) == 0)
            // Gefragt wird in der jeweils anderen Schreibweise.
            #expect(hex(ExactName.onDisk(sandbox.url(decomposed))) == hex(composed))
            #expect(hex(ExactName.onDisk(sandbox.url("Pl\u{00E4}ne"))) == hex("Pla\u{0308}ne"))
            // Was es nicht gibt, heisst wie gefragt.
            #expect(hex(ExactName.onDisk(sandbox.url("Fehlt \u{00E4}"))) == hex("Fehlt a\u{0308}"))
            // Ein Link, der woanders hinzeigt, heisst wie gefragt und nicht wie sein Ziel.
            try FileManager.default.createSymbolicLink(at: sandbox.url("alias"), withDestinationURL: sandbox.url(composed))
            #expect(ExactName.onDisk(sandbox.url("alias")) == "alias")
        }
    }

    @Test func appliesASpellingOfTheSameName() throws {
        try withSandbox { sandbox in
            try FileManager.default.createDirectory(at: sandbox.url(composed), withIntermediateDirectories: false)
            try Data("x".utf8).write(to: sandbox.url(composed).appendingPathComponent("inside.txt"))
            #expect(try exactNames(in: sandbox.root) == [hex(decomposed)])
            ExactName.apply(composed, to: sandbox.url(composed))
            #expect(try exactNames(in: sandbox.root) == [hex(composed)])
            ExactName.apply(composed, to: sandbox.url(composed))
            #expect(try exactNames(in: sandbox.root) == [hex(composed)])
            ExactName.apply(decomposed, to: sandbox.url(composed))
            #expect(try exactNames(in: sandbox.root) == [hex(decomposed)])
            #expect(exists(sandbox.url(composed).appendingPathComponent("inside.txt")))
        }
    }

    /// Ein anderer Name ist kein Fall für diese Funktion: nichts wird verschoben oder ersetzt.
    @Test func neverMovesOrReplacesAnything() throws {
        try withSandbox { sandbox in
            try Data("first".utf8).write(to: sandbox.url("first.txt"))
            try Data("second".utf8).write(to: sandbox.url("second.txt"))
            ExactName.apply("second.txt", to: sandbox.url("first.txt"))
            ExactName.apply("third.txt", to: sandbox.url("first.txt"))
            ExactName.apply("../first.txt", to: sandbox.url("first.txt"))
            ExactName.apply(composed, to: sandbox.url("missing " + composed))
            #expect(try exactNames(in: sandbox.root) == [hex("first.txt"), hex("second.txt")])
            #expect(try String(contentsOf: sandbox.url("second.txt"), encoding: .utf8) == "second")
        }
    }
}

@Suite struct OperationMarkerTests {
    @Test func setCheckClear() throws {
        try withSandbox { sandbox in
            let directory = sandbox.url("staging")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let id = UUID()
            #expect(!OperationMarker.isSet(id, on: directory))
            try OperationMarker.set(id, on: directory)
            #expect(OperationMarker.isSet(id, on: directory))
            #expect(!OperationMarker.isSet(UUID(), on: directory))

            // Die Marke wandert beim Umbenennen mit.
            let moved = sandbox.url("published")
            try FileManager.default.moveItem(at: directory, to: moved)
            #expect(OperationMarker.isSet(id, on: moved) && !OperationMarker.isSet(id, on: directory))

            OperationMarker.clear(from: moved)
            #expect(!OperationMarker.isSet(id, on: moved))
            // Fehlt die Marke oder der Ordner, geschieht nichts.
            OperationMarker.clear(from: moved)
            OperationMarker.clear(from: sandbox.url("missing"))
        }
    }

    /// Die Marke gilt nur an einem echten Ordner und nur mit genau dem erwarteten Wert.
    @Test func onlyARealFolderWithTheExactValueCounts() throws {
        try withSandbox { sandbox in
            let files = FileManager.default
            let id = UUID()
            let directory = sandbox.url("marked")
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try OperationMarker.set(id, on: directory)

            try files.createSymbolicLink(at: sandbox.url("alias"), withDestinationURL: directory)
            #expect(!OperationMarker.isSet(id, on: sandbox.url("alias")))
            #expect(OperationMarker.isSet(id, on: directory))

            let file = sandbox.url("file")
            try Data().write(to: file)
            try OperationMarker.set(id, on: file)
            #expect(!OperationMarker.isSet(id, on: file))
            #expect(!OperationMarker.isSet(id, on: sandbox.url("missing")))

            for value in [id.uuidString + "x", String(id.uuidString.dropLast()), ""] {
                let bytes = Array(value.utf8)
                #expect(setxattr(directory.path, OperationMarker.attributeName, bytes, bytes.count, 0, 0) == 0)
                #expect(!OperationMarker.isSet(id, on: directory), "\(value)")
            }
        }
    }

    @Test func settingOnAMissingFolderThrows() throws {
        try withSandbox { sandbox in
            #expect(throws: (any Error).self) { try OperationMarker.set(UUID(), on: sandbox.url("missing")) }
        }
    }
}
