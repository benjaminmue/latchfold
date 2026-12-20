import Foundation

/// Die am System angeschlossenen Disk-Images, gelesen aus `hdiutil info -plist`.
struct AttachedImages {
    struct Image: Equatable {
        /// Gerät des ganzen Images, zum Beispiel `/dev/disk4`.
        let device: String
        let mountpoints: [String]
    }

    let images: [Image]

    /// Liest die Ausgabe des Werkzeugs. Was sich nicht lesen lässt, ergibt eine leere Liste.
    init(listing: String) {
        let root = try? PropertyListSerialization.propertyList(from: Data(listing.utf8), format: nil)
        let entries = (root as? [String: Any])?["images"] as? [[String: Any]] ?? []
        images = entries.compactMap { entry in
            let entities = entry["system-entities"] as? [[String: Any]] ?? []
            let devices = entities.compactMap { $0["dev-entry"] as? String }
            // Das ganze Gerät hat den kürzesten Namen, seine Partitionen hängen ein Kürzel an.
            guard let device = devices.min(by: { $0.count < $1.count }) else { return nil }
            return Image(device: device, mountpoints: entities.compactMap { $0["mount-point"] as? String })
        }
    }

    /// Das Gerät des Images, dessen Volume an diesem Ordner hängt.
    func device(mountedAt mountpoint: URL) -> String? {
        let wanted = CanonicalPath.of(mountpoint)
        return images.first { image in
            image.mountpoints.contains { CanonicalPath.of(URL(fileURLWithPath: $0)) == wanted }
        }?.device
    }
}

extension DiskImageTool {
    /// Hängt aus und stellt sicher, dass danach auch das Gerät des Images weg ist.
    ///
    /// Die Werkzeuge können das Volume lösen und beim Abhängen des Geräts mit "belegt"
    /// scheitern. Der Ordner wäre dann verschwunden, das entschlüsselte Gerät hinge aber weiter
    /// am System und liesse sich ohne Passwort wieder einhängen. In diesem Fall wird das Gerät
    /// direkt abgehängt. Solange das Volume selbst noch hängt, bleibt es bei `inUse`: erzwungen
    /// wird nichts.
    func detachCompletely(mountpoint: URL, unmount: () throws -> Void) throws {
        let listing = try? runner.run(Command(executable: SystemTool.hdiutil, arguments: ["info", "-plist"]))
        let device = AttachedImages(listing: listing?.output ?? "").device(mountedAt: mountpoint)
        do {
            try unmount()
        } catch DiskImageError.inUse where !MountTable.isMountpoint(mountpoint) {
            guard let device else { throw DiskImageError.inUse }
            try eject(device)
        }
    }

    /// Hängt ein Gerät ab, dessen Volume schon gelöst ist. Der Kern gibt es mitunter erst nach
    /// einem Augenblick frei, deshalb wenige Versuche mit kurzer Pause.
    private func eject(_ device: String) throws {
        let command = Command(executable: SystemTool.hdiutil, arguments: ["detach", device])
        for attempt in 1 ... AttachedImages.ejectAttempts {
            do {
                try runner.runChecked(command, classify: HdiutilImageTool.classify)
                return
            } catch DiskImageError.inUse where attempt < AttachedImages.ejectAttempts {
                Thread.sleep(forTimeInterval: AttachedImages.ejectPause)
            }
        }
    }
}

extension AttachedImages {
    static let ejectAttempts = 5
    static let ejectPause: TimeInterval = 0.3
}
