import Foundation
import LatchFoldCore

extension VaultEngine {
    /// Hebt den Schutz auf: der Inhalt zieht als gewöhnlicher Ordner zurück, das Paket verschwindet.
    ///
    /// Der Ordner muss gesperrt sein. Die Kopie wird gegen das Image geprüft, bevor das Paket
    /// gelöscht wird. Wurde das Volume im Image von aussen ersetzt, wirft der Vorgang
    /// `VaultError.volumeReplaced` und lässt das Paket stehen: erst nach einem Entsperren mit
    /// bestätigter Warnung geht es weiter.
    ///
    /// - Returns: Den wiederhergestellten Ordner.
    @discardableResult
    public func removeProtection(
        package: VaultPackage,
        folderKey: FolderKey,
        progress: ProgressHandler = { _ in }
    ) throws -> URL {
        let entry = try prepareRemoval(of: package)
        try finishing(entry) {
            try runRemoval(entry, folderKey: folderKey, progress: progress)
        }
        return package.folder
    }

    /// Prüft alle Voraussetzungen und schreibt das Journal. Entfernt höchstens den leeren Ordner,
    /// der vom letzten Entsperren übrig ist.
    func prepareRemoval(of package: VaultPackage) throws -> JournalEntry {
        guard package.isComplete else {
            throw VaultError.notAPackage(package.url.path)
        }
        guard !isUnlocked(package) else {
            throw VaultError.alreadyUnlocked
        }
        let entry = JournalEntry(operation: .removeProtection, package: package)
        guard !FileManager.default.fileExists(atPath: entry.staging) else {
            throw VaultError.destinationExists(entry.staging)
        }
        try removeLeftoverDirectory(package.folder)
        try journal.write(entry)
        return entry
    }

    func runRemoval(_ entry: JournalEntry, folderKey: FolderKey, progress: ProgressHandler) throws {
        let package = VaultPackage(directory: entry.sourceURL)
        let mountpoint = entry.mountpointURL
        let staging = entry.stagingURL
        try progress(.prepared)

        try FileManager.default.createDirectory(at: mountpoint, withIntermediateDirectories: true)
        try images.attach(image: package.image, mountpoint: mountpoint, passphrase: folderKey.hexPassphrase)
        try confirmVolume(of: package, at: mountpoint, acceptingReplacement: false)
        try progress(.imageAttached)

        // Wie gross der Inhalt ist, zeigt sich erst im eingehängten Image.
        let content = try TreeManifest.scan(mountpoint, hashing: false, ignoring: VolumeRoot.systemNames)
        try SpaceRequirement.require(
            SpaceRequirement.forCopy(ofBytes: content.totalBytes), on: space.space(at: package.url)
        )
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        try copyVolumeContents(of: mountpoint, to: staging)
        try progress(.contentCopied)

        try verify(copy: staging, against: mountpoint)
        try progress(.contentVerified)

        try detachTemporaryMount(at: mountpoint)
        try VolumeRoot.stripSystemItems(from: staging)
        try progress(.imageDetached)

        try commit(entry, progress: progress)
    }
}
