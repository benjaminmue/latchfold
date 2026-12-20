import Foundation
import LatchFoldCore

extension VaultEngine {
    /// Ob der Ordner des Pakets gerade entsperrt ist.
    public func isUnlocked(_ package: VaultPackage) -> Bool {
        MountTable.isMountpoint(package.folder)
    }

    /// Entsperrt: blendet das Paket aus und hängt das Image am Ort des Ordners ein.
    ///
    /// Wirft `DiskImageError.wrongPassphrase`, wenn der Schlüssel nicht zum Image passt.
    /// Scheitert das Entsperren, ist danach alles wie vorher.
    ///
    /// - Returns: Den Ordner, in dem der Inhalt jetzt liegt.
    @discardableResult
    public func unlock(package: VaultPackage, folderKey: FolderKey) throws -> URL {
        guard package.isComplete else {
            throw VaultError.notAPackage(package.url.path)
        }
        let mountpoint = package.folder
        guard !isUnlocked(package) else {
            throw VaultError.alreadyUnlocked
        }
        // Nach einem Neustart steht vom letzten Entsperren noch ein leerer Ordner da.
        try removeLeftoverDirectory(mountpoint)
        try FileManager.default.createDirectory(at: mountpoint, withIntermediateDirectories: false)
        do {
            try images.attach(image: package.image, mountpoint: mountpoint, passphrase: folderKey.hexPassphrase)
            try growIfMostlyFull(package, passphrase: folderKey.hexPassphrase)
            try alignVolumeName(at: mountpoint, with: package.displayName)
            try setHidden(true, package.url)
        } catch {
            try? relock(package: package)
            throw error
        }
        return mountpoint
    }

    /// Sperrt einen entsperrten Ordner wieder: aushängen, leeren Ordner entfernen, Paket zeigen.
    ///
    /// Wirft `DiskImageError.inUse`, solange ein Prozess etwas im Ordner offen hält. Dann bleibt
    /// der Ordner entsperrt, und der Aufrufer versucht es später erneut. Ist nichts eingehängt,
    /// etwa nach einem Neustart, wird nur aufgeräumt.
    public func relock(package: VaultPackage) throws {
        if isUnlocked(package) {
            try images.detach(mountpoint: package.folder)
        }
        try setHidden(false, package.url)
        try removeLeftoverDirectory(package.folder)
    }

    /// Neue Images sind klein, damit ein Ordner mit wenig Inhalt wenig Platz belegt. Ist das
    /// Volume mehr als zur Hälfte gefüllt, wird es hier verdoppelt. Das geht nur ausgehängt und
    /// nur mit dem Schlüssel, also genau beim Entsperren.
    private func growIfMostlyFull(_ package: VaultPackage, passphrase: String) throws {
        let mountpoint = package.folder
        guard let capacity = SpaceRequirement.grownCapacity(
            of: try space.space(at: mountpoint), on: try space.space(at: package.url)
        ) else { return }
        try images.detach(mountpoint: mountpoint)
        // Scheitert das Vergrössern, bleibt das Image, wie es war, und wird wieder eingehängt.
        try? images.resize(image: package.image, capacityBytes: capacity, passphrase: passphrase)
        try images.attach(image: package.image, mountpoint: mountpoint, passphrase: passphrase)
    }

    /// Wurde das Paket im gesperrten Zustand umbenannt, trägt das Volume noch den alten Namen.
    private func alignVolumeName(at mountpoint: URL, with name: String) throws {
        let current = try mountpoint.resourceValues(forKeys: [.volumeNameKey]).volumeName
        if current != name {
            try images.renameVolume(at: mountpoint, to: name)
        }
    }

    private func setHidden(_ hidden: Bool, _ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isHidden = hidden
        try url.setResourceValues(values)
    }
}

extension VaultEngine {
    /// Vernichtet einen geschützten Ordner endgültig. Nicht umkehrbar.
    ///
    /// Zuerst verschwindet der Header mit allen Schlüsselslots: ohne ihn öffnet nichts mehr das
    /// Image, auch wenn das Löschen danach abbricht. Ist der Ordner gerade entsperrt, wird er
    /// vorher ausgehängt, soweit das ohne Zwang geht.
    public func destroy(package: VaultPackage) throws {
        guard package.isComplete else {
            throw VaultError.notAPackage(package.url.path)
        }
        try FileManager.default.removeItem(at: package.header)
        if isUnlocked(package) {
            try? images.detach(mountpoint: package.folder)
        }
        try FileManager.default.removeItem(at: package.url)
        try? removeLeftoverDirectory(package.folder)
    }
}
