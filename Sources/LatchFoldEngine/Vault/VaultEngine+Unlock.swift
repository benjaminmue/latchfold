import Foundation
import LatchFoldCore

extension VaultEngine {
    /// Ob das Volume des Pakets am Ort des Ordners eingehängt ist.
    public func isMounted(_ package: VaultPackage) -> Bool {
        MountTable.isMountpoint(package.folder)
    }

    /// Ob der Inhalt des Pakets gerade entschlüsselt erreichbar ist: als eingehängter Ordner,
    /// oder weil das Gerät des Images nach einem halben Aushängen noch am System hängt.
    public func isUnlocked(_ package: VaultPackage) -> Bool {
        isMounted(package) || images.isAttached(image: package.image)
    }

    /// Entsperrt: blendet das Paket aus und hängt das Image am Ort des Ordners ein.
    ///
    /// Wirft `DiskImageError.wrongPassphrase`, wenn der Schlüssel nicht zum Image passt, und
    /// `VaultError.volumeReplaced`, wenn das Volume im Image von aussen gelöscht oder neu
    /// formatiert wurde. Scheitert das Entsperren, ist danach alles wie vorher.
    ///
    /// - Parameter acceptingReplacedVolume: Der Benutzer hat die Warnung zum ersetzten Volume
    ///   gelesen und will trotzdem öffnen. Das neue Volume gilt von da an als das richtige.
    /// - Returns: Den Ordner, in dem der Inhalt jetzt liegt.
    @discardableResult
    public func unlock(
        package: VaultPackage, folderKey: FolderKey, acceptingReplacedVolume: Bool = false
    ) throws -> URL {
        guard package.isComplete else {
            throw VaultError.notAPackage(package.url.path)
        }
        let mountpoint = package.folder
        guard !isMounted(package) else {
            throw VaultError.alreadyUnlocked
        }
        // Hängt das Gerät noch von einem halben Aushängen, liesse sich das Image nicht erneut
        // anschliessen.
        try images.detachDevice(ofImage: package.image)
        // Nach einem Neustart steht vom letzten Entsperren noch ein leerer Ordner da.
        try removeLeftoverDirectory(mountpoint)
        // Nur für den Besitzer offen, bis das Volume daran hängt. Danach gelten die Rechte an
        // der Wurzel des Volumes, also die des Ordners, wie er gesperrt wurde.
        try PrivateDirectory.create(at: mountpoint)
        // Der Ordner heisst wie das Original, auch in der Schreibweise seiner Umlaute.
        ExactName.apply(package.exactFolderName, to: mountpoint)
        do {
            try images.attach(image: package.image, mountpoint: mountpoint, passphrase: folderKey.hexPassphrase)
            try growIfMostlyFull(package, passphrase: folderKey.hexPassphrase)
            try confirmVolume(of: package, at: mountpoint, acceptingReplacement: acceptingReplacedVolume)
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
    ///
    /// Gesperrt ist erst, wenn auch das Gerät des Images weg ist. Blieb es bei einem früheren
    /// Versuch hängen, oder hat jemand nur das Volume ausgeworfen, wird es hier abgehängt.
    public func relock(package: VaultPackage) throws {
        if isMounted(package) {
            try images.detach(mountpoint: package.folder)
        }
        try images.detachDevice(ofImage: package.image)
        try setHidden(false, package.url)
        try removeLeftoverDirectory(package.folder)
    }

    /// Ob am Ort des Ordners ein anderes Volume hängt als das, das beim Sperren angelegt wurde.
    /// Nur für eingehängte Ordner, deren Header das Volume kennt.
    public func hasReplacedVolume(_ package: VaultPackage) -> Bool {
        guard isMounted(package), let expected = (try? package.readHeader())?.volumeID else { return false }
        return VolumeRoot.identifier(at: package.folder) != expected
    }

    /// Vergleicht das Volume an `mountpoint` mit dem im Header vermerkten.
    ///
    /// Pakete aus älteren Versionen kennen ihr Volume noch nicht und lernen es hier. Nach einer
    /// bestätigten Warnung wird das neue Volume vermerkt, damit sie nicht jedes Mal erscheint.
    func confirmVolume(of package: VaultPackage, at mountpoint: URL, acceptingReplacement: Bool) throws {
        let expected = try package.readHeader().volumeID
        let current = VolumeRoot.identifier(at: mountpoint)
        guard current != expected else { return }
        if expected != nil, !acceptingReplacement {
            throw VaultError.volumeReplaced
        }
        try package.updateHeader { $0.volumeID = current }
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
        if isMounted(package) {
            try? images.detach(mountpoint: package.folder)
        }
        try? images.detachDevice(ofImage: package.image)
        try FileManager.default.removeItem(at: package.url)
        try? removeLeftoverDirectory(package.folder)
    }
}
