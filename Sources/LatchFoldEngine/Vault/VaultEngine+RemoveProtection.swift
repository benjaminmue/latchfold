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
        let entry = JournalEntry(operation: .removeProtection, package: package, folderName: package.exactFolderName)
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

        // Ein leerer Rest eines früheren Versuchs trüge noch die Rechte von damals.
        try removeLeftoverDirectory(mountpoint)
        try PrivateDirectory.create(at: mountpoint)
        try images.attach(image: package.image, mountpoint: mountpoint, passphrase: folderKey.hexPassphrase)
        try confirmVolume(of: package, at: mountpoint, acceptingReplacement: false)
        try progress(.imageAttached)

        // Wie gross der Inhalt ist, zeigt sich erst im eingehängten Image.
        let content = try TreeManifest.scan(mountpoint, hashing: false, ignoring: VolumeRoot.systemNames)
        try SpaceRequirement.require(
            SpaceRequirement.forCopy(ofBytes: content.totalBytes), on: space.space(at: package.url)
        )
        // Die Kopie bleibt bei 0700, über das Umbenennen an ihren Ort hinaus, bis `finalize`
        // als Letztes die Rechte und die Liste des Originals setzt. Endet die App vorher,
        // steht der Klartext so lange nur dem Besitzer offen.
        try createStaging(for: entry)
        try copyVolumeContents(of: mountpoint, to: staging)
        try progress(.contentCopied)

        try verify(copy: staging, against: mountpoint)
        try progress(.contentVerified)

        // Was der Ordner selbst trägt, liegt an der Wurzel des Volumes, siehe `RootAttributes`.
        let root = try RootAttributes.read(at: mountpoint)
        try detachTemporaryMount(at: mountpoint)
        try VolumeRoot.stripSystemItems(from: staging)
        try root.applyMarks(to: staging)
        try progress(.imageDetached)

        var verified = entry
        verified.restoredAccess = root.access
        try commit(verified, progress: progress)
    }
}
