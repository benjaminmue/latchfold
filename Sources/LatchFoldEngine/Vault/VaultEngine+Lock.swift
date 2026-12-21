import Foundation
import LatchFoldCore

/// Ein geprüfter, im Journal vermerkter Auftrag zum Sperren.
struct LockPlan: Equatable, Sendable {
    let entry: JournalEntry
    let imageCapacityBytes: Int64
}

extension VaultEngine {
    /// Sperrt einen Ordner: sein Inhalt zieht in ein verschlüsseltes Image, der Klartext
    /// verschwindet.
    ///
    /// Reihenfolge: Platz prüfen, Image anlegen und einhängen, kopieren, Kopie gegen das
    /// Original prüfen, aushängen, Header schreiben, und erst dann den Klartext löschen.
    /// Scheitert ein Schritt davor, bleibt der Ordner, wie er war.
    ///
    /// Der Ordner darf sich währenddessen nicht ändern. Hält ein Programm darin etwas zum
    /// Schreiben offen, wirft der Vorgang `VaultError.sourceInUse`. Wer nur liest, stört nicht. Sieht der Ordner vor dem Löschen nicht mehr
    /// aus wie vor dem Kopieren, wirft er `VaultError.sourceChanged`. In beiden Fällen bleibt
    /// der Ordner mit allem, was inzwischen darin steht, und es gibt kein Paket.
    ///
    /// Ein Ordner, den macOS nachher nicht löschen liesse, wird abgelehnt, bevor etwas
    /// entsteht (`VaultError.cannotRemoveOriginal`), siehe `RemovalCheck`. Scheitert das
    /// Löschen trotzdem, wirft der Vorgang `VaultError.originalRemains`: das Paket ist dann
    /// vollständig und steht an seinem Ort.
    ///
    /// - Parameters:
    ///   - header: Aus `VaultHeader.create`. Muss zu `folderKey` gehören.
    /// - Returns: Das Paket am Ort des Ordners.
    @discardableResult
    public func lock(
        folder: URL,
        header: VaultHeader,
        folderKey: FolderKey,
        progress: ProgressHandler = { _ in }
    ) throws -> VaultPackage {
        let plan = try prepareLock(of: folder, header: header, folderKey: folderKey)
        try finishing(plan.entry) {
            try runLock(plan, header: header, folderKey: folderKey, progress: progress)
        }
        return VaultPackage(directory: plan.entry.destinationURL)
    }

    /// Prüft alle Voraussetzungen und schreibt das Journal. Verändert sonst nichts.
    ///
    /// - Parameter removal: Prüft, ob sich das Original nachher löschen lässt. Tests fragen
    ///   für einen anderen Benutzer.
    func prepareLock(
        of folder: URL, header: VaultHeader, folderKey: FolderKey, removal: RemovalCheck = RemovalCheck()
    ) throws -> LockPlan {
        try header.validate()
        try header.requireOwnKey(folderKey)

        let package = VaultPackage(protecting: folder)
        try requirePlainFolder(package.folder)
        let entry = JournalEntry(operation: .lock, package: package, folderName: ExactName.onDisk(package.folder))
        for occupied in [entry.destination, entry.staging, entry.retiredSourceURL.path]
        where FileManager.default.fileExists(atPath: occupied) {
            throw VaultError.destinationExists(occupied)
        }
        // Wer jetzt schon etwas zum Schreiben offen hält, schriebe auch während des Sperrens.
        let holders = openFiles(package.folder).processNames
        guard holders.isEmpty else {
            throw VaultError.sourceInUse(processNames: holders)
        }

        // Zuerst die Namen, dann der Inhalt: ein reservierter Eintrag wird so nie geöffnet.
        if let reserved = try VolumeRoot.firstSystemName(in: package.folder) {
            throw VaultError.reservedName(reserved)
        }
        let content = try TreeManifest.scan(package.folder, hashing: false)
        // Vor dem Kopieren: `ditto` bliebe an einer FIFO hängen, bis jemand hineinschreibt.
        if let special = content.firstSpecialFile {
            throw VaultError.specialFile(relativePath: special)
        }
        // Vor allem, was entsteht: liesse sich das Original nachher nicht löschen, stünde der
        // Klartext neben dem fertigen Paket. Dieselben Pfade, kein zweiter Gang durch den Baum.
        if let finding = try removal.firstObstacle(in: package.folder, entries: content.entries.keys) {
            throw VaultError.cannotRemoveOriginal(relativePath: finding.relativePath, reason: finding.obstacle)
        }
        let volume = try space.space(at: package.folder)
        try SpaceRequirement.require(SpaceRequirement.forImage(holdingBytes: content.totalBytes), on: volume)

        try journal.write(entry)
        return LockPlan(
            entry: entry,
            imageCapacityBytes: SpaceRequirement.imageCapacity(holdingBytes: content.totalBytes, on: volume)
        )
    }

    func runLock(_ plan: LockPlan, header: VaultHeader, folderKey: FolderKey, progress: ProgressHandler) throws {
        let entry = plan.entry
        let staged = VaultPackage(directory: entry.stagingURL)
        let mountpoint = entry.mountpointURL
        let passphrase = folderKey.hexPassphrase
        try progress(.prepared)

        try createStaging(for: entry)
        try PrivateDirectory.create(at: mountpoint)
        try images.create(
            image: staged.image,
            capacityBytes: plan.imageCapacityBytes,
            volumeName: entry.sourceURL.lastPathComponent,
            passphrase: passphrase
        )
        try progress(.imageCreated)

        try images.attach(image: staged.image, mountpoint: mountpoint, passphrase: passphrase)
        // Die Wurzel eines neuen Volumes steht mit 0755 da. Geschlossen wird sie, bevor Inhalt
        // hineinkommt. Die Rechte des Originals folgen zuletzt, unmittelbar vor dem Aushängen.
        try PrivateDirectory.close(mountpoint)
        VolumeRoot.disableEventLog(at: mountpoint)
        // Der Header merkt sich das Volume, damit ein späteres Löschen von aussen auffällt.
        var header = header
        header.volumeID = VolumeRoot.identifier(at: mountpoint)
        try progress(.imageAttached)

        // Seit der Prüfung ist Zeit vergangen, das Image anzulegen dauert. Liegt am Ort des
        // Ordners inzwischen etwas anderes, etwa ein symbolischer Link, dem `ditto` folgen
        // würde, wird nichts kopiert.
        try requirePlainFolder(entry.sourceURL)
        // Was der Ordner selbst trägt. Gelesen vor dem Zustand: ändert es sich danach, fällt
        // das am Zustand auf.
        let root = try RootAttributes.read(at: entry.sourceURL)
        // Der Zustand vor dem Kopieren. Was sich danach am Original ändert, steht nicht sicher
        // in der Kopie, auch wenn der Vergleich der Inhalte gleich noch stimmt.
        let sourceFingerprint = try TreeFingerprint.scan(entry.sourceURL)
        try copyContents(of: entry.sourceURL, to: mountpoint)
        try progress(.contentCopied)

        try verify(copy: mountpoint, against: entry.sourceURL)
        try progress(.contentVerified)

        if let folderIcon {
            try VolumeRoot.installIcon(folderIcon, at: mountpoint)
        }
        // Zuletzt: mit Rechten 0555 an der Wurzel liesse sich im Volume nichts mehr anlegen.
        try root.apply(to: mountpoint)
        try detachTemporaryMount(at: mountpoint)
        try progress(.imageDetached)

        try staged.writeHeader(header)
        try hideExtension(of: staged.url)
        try progress(.headerWritten)

        try commit(entry, sourceFingerprint: sourceFingerprint, progress: progress)
    }

    private func requirePlainFolder(_ folder: URL) throws {
        guard isPlainFolder(folder) else {
            throw VaultError.notAFolder(folder.path)
        }
    }

    /// Finder zeigt das Paket ohne `.latchfold`, sofern der Benutzer nicht alle Endungen
    /// eingeblendet hat. Die Marke bleibt beim Umbenennen an den endgültigen Ort erhalten.
    private func hideExtension(of package: URL) throws {
        var package = package
        var values = URLResourceValues()
        values.hasHiddenExtension = true
        try package.setResourceValues(values)
    }
}
