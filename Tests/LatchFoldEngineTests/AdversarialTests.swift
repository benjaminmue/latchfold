import Foundation
import LatchFoldCore
import Testing
@testable import LatchFoldEngine

/// Angriffe auf die Dateien, mit denen die Engine arbeitet: ein Header von anderswo, ein
/// Ordner, der während des Sperrens ausgetauscht wird, Links, die aus dem Ordner hinauszeigen.
/// Geprüft wird jeweils, dass nichts Fremdes gelesen, kopiert oder gelöscht wird.
@Suite(.serialized) struct AdversarialEngineTests {
    /// Ein Paket mit Image-Ordner, dessen `header.json` der Test selbst hinlegt.
    private func packageShell(_ sandbox: Sandbox, _ name: String) throws -> VaultPackage {
        let package = VaultPackage(protecting: sandbox.url(name))
        try FileManager.default.createDirectory(at: package.image, withIntermediateDirectories: true)
        return package
    }

    /// `header.json` ist nicht vertrauenswürdig. Gelesen wird nur eine gewöhnliche, kleine
    /// Datei: kein Link (auch nicht auf einen echten Header), keine FIFO, nichts Riesiges.
    @Test func hostileHeaderFilesAreNotAPackage() throws {
        try withSandbox { sandbox in
            let genuine = try TestVault.shared.get().header.encoded()
            let elsewhere = sandbox.url("elsewhere.json")
            try genuine.write(to: elsewhere)
            let files = FileManager.default

            let linked = try packageShell(sandbox, "Linked")
            try files.createSymbolicLink(at: linked.header, withDestinationURL: elsewhere)
            let endless = try packageShell(sandbox, "Endless")
            try files.createSymbolicLink(atPath: endless.header.path, withDestinationPath: "/dev/zero")
            let piped = try packageShell(sandbox, "Piped")
            #expect(mkfifo(piped.header.path, 0o600) == 0)
            let huge = try packageShell(sandbox, "Huge")
            try (genuine + Data(repeating: 0x20, count: VaultPackage.maximumHeaderBytes)).write(to: huge.header)

            for package in [linked, endless, piped, huge] {
                #expect(throws: VaultError.notAPackage(package.url.path), "\(package.displayName)") {
                    try package.readHeader()
                }
            }
            // Derselbe Inhalt als gewöhnliche Datei ist ein Header.
            let honest = try packageShell(sandbox, "Honest")
            try genuine.write(to: honest.header)
            #expect(try honest.readHeader() == TestVault.shared.get().header)
        }
    }

    /// Zwischen Prüfung und Kopieren tauscht jemand den Ordner gegen einen Link auf einen
    /// fremden Ordner. Das Sperren bricht ab, der fremde Ordner bleibt, wie er war, und nichts
    /// von ihm landet in einem Paket.
    @Test func folderSwappedForALinkWhileLockingIsRefused() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let folder = try sandbox.makeFolder()
            let victim = try sandbox.makeFolder("Victim")
            let before = try contents(of: victim)

            let plan = try engine.prepareLock(of: folder, header: vault.header, folderKey: vault.folderKey)
            try FileManager.default.moveItem(at: folder, to: sandbox.url("moved away"))
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: victim)

            #expect(throws: VaultError.notAFolder(folder.path)) {
                try engine.finishing(plan.entry) {
                    try engine.runLock(plan, header: vault.header, folderKey: vault.folderKey, progress: { _ in })
                }
            }
            #expect(try contents(of: victim) == before)
            #expect(try contents(of: sandbox.url("moved away")) == contents(of: victim))
            #expect(!exists(VaultPackage(protecting: folder).url))
            #expect(!exists(plan.entry.stagingURL))
            #expect(!MountTable.isMountpoint(plan.entry.mountpointURL))
            try #expect(VaultJournal(directory: sandbox.journalDirectory).pendingFiles().isEmpty)
        }
    }

    /// Ein Link im Ordner, der nach aussen zeigt, wird als Link gesperrt. Sein Ziel wird weder
    /// mitkopiert noch beim Löschen des Klartexts angefasst, und nach dem Aufheben des
    /// Schutzes ist er wieder derselbe Link.
    @Test func linksLeadingOutOfTheFolderAreKeptAsLinks() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let victim = try sandbox.makeFolder("Victim")
            let before = try contents(of: victim)
            let folder = try sandbox.makeFolder()
            try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("escape"), withDestinationURL: victim)
            try FileManager.default.createSymbolicLink(
                atPath: folder.appendingPathComponent("up").path, withDestinationPath: "../Victim/a.txt"
            )
            let original = try contents(of: folder)
            #expect(original.entries["escape"] == .symbolicLink(destination: victim.path))

            let package = try engine.lock(folder: folder, header: vault.header, folderKey: vault.folderKey)
            #expect(try contents(of: victim) == before)
            try engine.removeProtection(package: package, folderKey: vault.folderKey)
            #expect(try contents(of: folder) == original)
            #expect(try contents(of: victim) == before)
        }
    }

    /// Am Ort, an dem das Volume eingehängt würde, liegt ein Link auf einen fremden Ordner.
    /// Entsperrt wird nicht, und über den Link wird nichts eingehängt oder gelöscht.
    @Test func linkAtTheMountpointStopsTheUnlock() throws {
        try withSandbox { sandbox in
            let engine = sandbox.engine()
            let vault = try TestVault.shared.get()
            let victim = try sandbox.makeFolder("Victim")
            let before = try contents(of: victim)
            let package = try engine.lock(folder: sandbox.makeFolder(), header: vault.header, folderKey: vault.folderKey)
            try FileManager.default.createSymbolicLink(at: package.folder, withDestinationURL: victim)

            #expect(throws: VaultError.mountpointOccupied(package.folder.path)) {
                try engine.unlock(package: package, folderKey: vault.folderKey)
            }
            #expect(!MountTable.isMountpoint(victim) && !engine.isUnlocked(package))
            #expect(try contents(of: victim) == before)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: package.folder.path) == victim.path)
        }
    }
}
