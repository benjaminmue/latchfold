import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldEngine

/// Was ein Ordner selbst trägt, roh gelesen: ohne die Auswahl von `RootAttributes`.
private struct RawRoot: Equatable, CustomStringConvertible {
    let mode: mode_t
    let flags: UInt32
    let accessControlList: Data?
    let extended: [String: Data]

    init(_ url: URL) throws {
        let status = try SystemCall.status(of: url.path)
        mode = status.st_mode & 0o7777
        flags = status.st_flags
        accessControlList = AccessControlList.read(at: url.path)
        extended = try ExtendedAttributes.read(at: url.path)
    }

    var description: String {
        let names = extended.keys.sorted().joined(separator: ",")
        return "mode \(String(mode, radix: 8)) flags \(flags) acl \(accessControlList?.count ?? -1) xattr [\(names)]"
    }
}

private func setAttribute(_ name: String, _ value: String, on url: URL) {
    let bytes = Array(value.utf8)
    #expect(setxattr(url.path, name, bytes, bytes.count, 0, XATTR_NOFOLLOW) == 0, "\(name)")
}

/// Eine Regel, die verbietet, und eine, die erlaubt. Keine hindert das Umbenennen des Ordners.
private let denyRule = "everyone deny add_file,delete_child,writeattr"

/// Der gesperrte Ordner behält, was er selbst trägt: entsperrt an der Wurzel des Volumes, nach
/// dem Entschützen am Ordner.
@Suite(.serialized) struct RootAttributesRoundTripTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var mode: mode_t = 0o755
        var rules: [String] = []
        var attributes: [String: String] = [:]
        var hidden = false
        var kind = ToolKind.diskutil

        static let all = [
            Case(testDescription: "0700", mode: 0o700),
            Case(testDescription: "0750 hdiutil", mode: 0o750, kind: .hdiutil),
            Case(testDescription: "0750 diskutil", mode: 0o750),
            Case(testDescription: "0555", mode: 0o555),
            Case(testDescription: "0500", mode: 0o500),
            Case(testDescription: "sticky", mode: 0o1777),
            Case(testDescription: "deny", rules: [denyRule]),
            Case(testDescription: "deny and allow", mode: 0o700, rules: [AccessList.read, denyRule]),
            Case(testDescription: "attribute", attributes: ["ch.bebamu.test.root": "wert", "user.zweites": ""]),
            Case(testDescription: "quarantine", attributes: ["com.apple.quarantine": "0083;5f000000;Safari;"]),
            Case(testDescription: "hidden", hidden: true),
            Case(
                testDescription: "everything", mode: 0o550, rules: [denyRule],
                attributes: ["ch.bebamu.test.root": "wert"], hidden: true, kind: .hdiutil
            ),
        ]
    }

    @Test(arguments: Case.all)
    func lockUnlockRelockAndRemoveProtectionKeepTheFolderItself(_ testCase: Case) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine(images: testCase.kind.tool)
            let folder = try sandbox.makeFolder()
            for (name, value) in testCase.attributes {
                setAttribute(name, value, on: folder)
            }
            // Eine Farbmarke von Finder: sie steht in derselben Information wie die Marke für das Icon.
            var finderInfo = [UInt8](repeating: 0, count: FinderInfo.length)
            finderInfo[9] = 0x0C
            #expect(setxattr(folder.path, FinderInfo.attributeName, finderInfo, finderInfo.count, 0, 0) == 0)
            if testCase.hidden {
                #expect(chflags(folder.path, UInt32(UF_HIDDEN)) == 0)
            }
            for rule in testCase.rules {
                try AccessList.add(rule, to: folder)
            }
            #expect(chmod(folder.path, testCase.mode) == 0)
            let original = try RawRoot(folder)
            let carried = try RootAttributes.read(at: folder)
            let content = try contents(of: folder)
            #expect(original.mode == testCase.mode)
            #expect((original.accessControlList != nil) == !testCase.rules.isEmpty)

            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(!exists(folder))
            #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted() == ["Tax 2026.latchfold", "journal"])

            // Entsperrt, zweimal: die Werte liegen im Image, nicht im Ordner, an dem es hängt.
            for _ in 1 ... 2 {
                try engine.unlock(package: package, folderKey: vault.folderKey)
                let mounted = try RawRoot(folder)
                #expect(mounted.mode == original.mode, "\(mounted)")
                #expect(mounted.accessControlList == original.accessControlList, "\(mounted)")
                #expect(mounted.flags == original.flags, "\(mounted)")
                #expect(try RootAttributes.read(at: folder) == carried, "\(mounted)")
                // Das Icon des Volumes bleibt neben der Farbmarke.
                #expect(FinderInfo.hasCustomIcon(at: folder))
                #expect(try contents(of: folder) == content)
                try engine.relock(package: package)
            }

            try engine.removeProtection(package: package, folderKey: vault.folderKey)
            let restored = try RawRoot(folder)
            #expect(restored == original, "\(restored) statt \(original)")
            #expect(try TreeManifest.scan(folder, hashing: true) == content)
            try #expect(sandbox.journal.pendingFiles().isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted() == ["Tax 2026", "journal"])
        }
    }

    /// Ein Ordner ohne Besonderheiten kommt zurück, wie ein neuer Ordner aussieht.
    @Test(arguments: ToolKind.allCases)
    func plainFolderStaysPlain(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine(images: kind.tool)
            let folder = try sandbox.makeFolder()
            let fresh = try RawRoot(folder)
            #expect(fresh.mode == 0o755 && fresh.accessControlList == nil && fresh.flags == 0)
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)

            try engine.unlock(package: package, folderKey: vault.folderKey)
            let mounted = try RawRoot(folder)
            #expect(mounted.mode == 0o755 && mounted.accessControlList == nil && mounted.flags == 0, "\(mounted)")
            #expect(Set(mounted.extended.keys).subtracting(RootAttributes.excludedNames) == [FinderInfo.attributeName], "\(mounted)")
            try engine.relock(package: package)

            try engine.removeProtection(package: package, folderKey: vault.folderKey)
            #expect(try RawRoot(folder) == fresh)
        }
    }

    /// Vererbt der Ordner darüber eine Zugriffsliste, bekäme sie jeder neue Ordner darin. Das
    /// Original hatte keine, also hat der wiederhergestellte auch keine.
    @Test func restoredFolderTakesNoAccessListFromItsParent() throws {
        try withSandbox { sandbox in
            let parent = sandbox.url("parent")
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            let folder = parent.appendingPathComponent("Tax 2026")
            try FileManager.default.moveItem(at: sandbox.makeFolder(), to: folder)
            try AccessList.add("everyone allow list,file_inherit,directory_inherit", to: parent)
            let probe = parent.appendingPathComponent("probe")
            try FileManager.default.createDirectory(at: probe, withIntermediateDirectories: false)
            #expect(AccessControlList.read(at: probe.path) != nil)
            try FileManager.default.removeItem(at: probe)
            let original = try RawRoot(folder)
            #expect(original.accessControlList == nil)

            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            try engine.removeProtection(package: package, folderKey: vault.folderKey)
            #expect(try RawRoot(folder) == original)
        }
    }

    /// Ändert sich während des Sperrens, was der Ordner selbst trägt, stünde im Image der alte
    /// Stand. Der Ordner bleibt dann, wie er jetzt ist.
    @Test(arguments: ["mode", "list", "attribute"])
    func changedFolderItselfDuringTheLockKeepsTheFolder(change: String) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            #expect(chmod(folder.path, 0o750) == 0)
            let content = try contents(of: folder)
            let tampering = TamperingRunner { _ in
                switch change {
                case "mode": #expect(chmod(folder.path, 0o700) == 0)
                case "list": try AccessList.add(denyRule, to: folder)
                default: setAttribute("ch.bebamu.test.root", "neu", on: folder)
                }
            }
            let vault = try TestVault.shared.get()
            #expect(throws: VaultError.sourceChanged) {
                try sandbox.engine(images: DiskutilImageTool(runner: tampering))
                    .lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            }
            #expect(try contents(of: folder) == content)
            #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.root.path).sorted() == ["Tax 2026", "journal"])
            try #expect(sandbox.journal.pendingFiles().isEmpty)
            let kept = try RawRoot(folder)
            #expect(kept.mode == (change == "mode" ? 0o700 : 0o750))
            #expect((kept.accessControlList != nil) == (change == "list"))
        }
    }

    /// Absturz beim Entschützen nach "geprüft": der nächste Start setzt Rechte und Liste, auch
    /// ein zweites Mal, und auch wenn der Ordner dann schon keine Schreibrechte mehr hat.
    @Test(arguments: [VaultStep.committed, .published, .sourceRemoved])
    func interruptedRemovalStillRestoresTheAccess(step: VaultStep) throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let folder = try sandbox.makeFolder()
            try AccessList.add(denyRule, to: folder)
            #expect(chmod(folder.path, 0o550) == 0)
            let original = try RawRoot(folder)
            let vault = try TestVault.shared.get()
            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)

            let entry = try engine.prepareRemoval(of: package)
            #expect(throws: Interrupted(step: step)) {
                try engine.runRemoval(entry, folderKey: vault.folderKey, progress: StepRecorder(failingAt: step).handle)
            }
            let journalFile = sandbox.journal.file(for: entry)
            let pending = try sandbox.journal.read(journalFile)
            #expect(pending.restoredAccess == RootAttributes.Access(mode: 0o550, accessControlList: original.accessControlList))
            #expect(pending.isConsistent)
            // Wie nach einem Absturz unmittelbar vor dem Entfernen des Journals.
            if step == .sourceRemoved {
                OperationMarker.clear(from: folder)
                try pending.restoredAccess?.apply(to: folder)
            }

            #expect(try sandbox.engine().recoverPendingOperations() == [RecoveryReport(journal: journalFile, outcome: .completed)])
            #expect(try RawRoot(folder) == original)
        }
    }

    /// Ist der Ordner bei einem zweiten Anlauf weg, wird das Journal trotzdem abgeschlossen.
    @Test func finishedRemovalWithoutItsFolderIsClosed() throws {
        try withSandbox { sandbox in
            let package = try VaultPackage(url: sandbox.url("Gone.latchfold"))
            let entry = JournalEntry(
                operation: .removeProtection, package: package, phase: .discarding,
                restoredAccess: RootAttributes.Access(mode: 0o700, accessControlList: nil)
            )
            try sandbox.journal.write(entry)
            let journalFile = sandbox.journal.file(for: entry)
            #expect(try sandbox.engine().recoverPendingOperations() == [RecoveryReport(journal: journalFile, outcome: .completed)])
            #expect(!exists(journalFile))
        }
    }
}

@Suite struct RootAttributesTests {
    @Test func readsWhatIsCarriedAndNothingElse() throws {
        try withSandbox { sandbox in
            let folder = sandbox.url("folder")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let plain = try RootAttributes.read(at: folder)
            #expect(plain == RootAttributes(access: .init(mode: 0o755, accessControlList: nil), flags: 0, extended: [:]))

            try OperationMarker.set(UUID(), on: folder)
            try FinderInfo.setHasCustomIcon(true, at: folder)
            #expect(chmod(folder.path, 0o6755) == 0)
            #expect(try RootAttributes.read(at: folder) == plain)

            setAttribute("ch.bebamu.test.root", "wert", on: folder)
            #expect(chflags(folder.path, UInt32(UF_HIDDEN | UF_NODUMP)) == 0)
            let marked = try RootAttributes.read(at: folder)
            #expect(marked.extended == ["ch.bebamu.test.root": Data("wert".utf8)])
            #expect(marked.flags == UInt32(UF_HIDDEN | UF_NODUMP))
            #expect(throws: (any Error).self) { try RootAttributes.read(at: sandbox.url("missing")) }
        }
    }

    /// Das Ziel bekommt genau die Attribute der Vorlage. Was es sonst trug, verschwindet, nur
    /// die Marke des Vorgangs und die für das Icon bleiben.
    @Test func applyReplacesWhatTheTargetCarried() throws {
        try withSandbox { sandbox in
            let source = sandbox.url("source")
            let target = sandbox.url("target")
            for folder in [source, target] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            setAttribute("ch.bebamu.test.root", "wert", on: source)
            setAttribute("ch.bebamu.test.same", "gleich", on: source)
            #expect(chflags(source.path, UInt32(UF_HIDDEN)) == 0)
            try AccessList.add(denyRule, to: source)
            #expect(chmod(source.path, 0o500) == 0)

            let marker = UUID()
            try OperationMarker.set(marker, on: target)
            try FinderInfo.setHasCustomIcon(true, at: target)
            var label = [UInt8](repeating: 0, count: FinderInfo.length)
            label[8] = 0x04
            label[9] = 0x0C
            #expect(setxattr(target.path, FinderInfo.attributeName, label, label.count, 0, 0) == 0)
            setAttribute("ch.bebamu.test.stale", "alt", on: target)
            setAttribute("ch.bebamu.test.root", "anders", on: target)
            setAttribute("ch.bebamu.test.same", "gleich", on: target)
            #expect(chflags(target.path, UInt32(UF_NODUMP)) == 0)
            try AccessList.add(AccessList.read, to: target)

            let attributes = try RootAttributes.read(at: source)
            try attributes.apply(to: target)
            #expect(try RootAttributes.read(at: target) == attributes)
            #expect(OperationMarker.isSet(marker, on: target))
            #expect(FinderInfo.hasCustomIcon(at: target))
            #expect(try SystemCall.status(of: target.path).st_mode & 0o7777 == 0o500)
            #expect(AccessList.text(of: target) == AccessList.text(of: source))
            // Ein zweites Mal ändert nichts und gelingt, obwohl das Ziel nicht mehr schreibbar ist.
            try attributes.apply(to: target)
            #expect(try RootAttributes.read(at: target) == attributes)
        }
    }

    @Test func whatCannotBeSetIsAnError() throws {
        try withSandbox { sandbox in
            let folder = sandbox.url("folder")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            #expect(throws: (any Error).self) { try AccessControlList.write(Data([1, 2, 3]), at: folder.path) }
            #expect(AccessControlList.read(at: folder.path) == nil)
            #expect(throws: (any Error).self) { try AccessControlList.write(nil, at: sandbox.url("missing").path) }
            #expect(throws: (any Error).self) { try ExtendedAttributes.read(at: sandbox.url("missing").path) }

            // Die Finder-Information hat eine feste Länge. Eine andere nimmt das System nicht an.
            var attributes = try RootAttributes.read(at: folder)
            attributes.extended[FinderInfo.attributeName] = Data([1])
            #expect(throws: (any Error).self) { try attributes.applyMarks(to: folder) }
            #expect(FinderInfo.withoutCustomIcon(Data([1])) == Data([1]))
        }
    }

    @Test func liftingRestrictionsMakesAFolderRemovable() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            try AccessList.add(denyRule, to: folder)
            #expect(chmod(folder.path, 0o555) == 0)
            #expect(throws: (any Error).self) { try FileManager.default.removeItem(at: folder) }
            RootAttributes.liftRestrictions(from: folder)
            #expect(AccessControlList.read(at: folder.path) == nil)
            try FileManager.default.removeItem(at: folder)
        }
    }
}

@Suite struct TreeFingerprintRootTests {
    /// Was die Wurzel selbst trägt, zählt. Beim unterbrochenen Löschen zählt es nicht mehr.
    @Test(arguments: ["mode", "list", "attribute", "flags"])
    func theRootItselfCounts(change: String) throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let recorded = try TreeFingerprint.scan(folder)
            switch change {
            case "mode": #expect(chmod(folder.path, 0o700) == 0)
            case "list": try AccessList.add(AccessList.read, to: folder)
            case "attribute": setAttribute("ch.bebamu.test.root", "wert", on: folder)
            default: #expect(chflags(folder.path, UInt32(UF_HIDDEN)) == 0)
            }
            let changed = try TreeFingerprint.scan(folder)
            #expect(changed != recorded)
            #expect(changed.root != recorded.root && changed.entries == recorded.entries)
            #expect(recorded.covers(changed))
            #expect(TreeFingerprint(encoded: changed.encoded) == changed)
        }
    }

    /// Zeiten und Grösse der Wurzel zählen nicht: ein neuer und wieder gelöschter Eintrag
    /// ändert beide.
    @Test func timesAndSizeOfTheRootDoNotCount() throws {
        try withSandbox { sandbox in
            let folder = try sandbox.makeFolder()
            let recorded = try TreeFingerprint.scan(folder)
            let extra = folder.appendingPathComponent("extra.txt")
            try Data("x".utf8).write(to: extra)
            try FileManager.default.removeItem(at: extra)
            #expect(try TreeFingerprint.scan(folder) == recorded)
        }
    }
}
