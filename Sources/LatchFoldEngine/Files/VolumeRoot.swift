import Foundation
import LatchFoldCore
import ImageIO

enum MountTable {
    /// Ob an genau diesem Ordner ein Volume eingehängt ist.
    static func isMountpoint(_ url: URL) -> Bool {
        device(mountedAt: url) != nil
    }

    /// Das Gerät des Volumes, das an genau diesem Ordner hängt, zum Beispiel `/dev/disk5s1`.
    ///
    /// Der Kernel führt den Ordner in der Schreibweise, die auf der Disk steht. Verglichen
    /// wird nach der Bedeutung, damit ein Umlaut in der anderen Schreibweise denselben Ordner
    /// meint, siehe `ExactName`.
    static func device(mountedAt url: URL) -> String? {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return nil }
        let mountedOn = FixedField.string(from: &info.f_mntonname)
        return mountedOn == FolderPath.resolved(url) ? FixedField.string(from: &info.f_mntfromname) : nil
    }
}

/// Felder fester Länge in den Strukturen des Systems (`statfs`, libproc).
enum FixedField {
    /// Liest einen nullterminierten Text aus einem solchen Feld.
    static func string<Field>(from field: inout Field) -> String {
        withUnsafeBytes(of: &field) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}

/// Was nur zum Volume gehört und nicht zum Inhalt des Ordners.
enum VolumeRoot {
    static let iconFileName = ".VolumeIcon.icns"

    /// Einträge direkt unter der Wurzel, die das System oder LatchFold selbst anlegen.
    /// Sie zählen beim Vergleich nicht mit und werden nicht in den Ordner zurückkopiert.
    static let systemNames: Set<String> = [
        iconFileName, eventLogDirectoryName, ".Spotlight-V100", ".Trashes", ".TemporaryItems", ".DocumentRevisions-V100",
    ]

    /// Kennung des Volumes, das an diesem Ordner hängt. Sie entsteht beim Formatieren und
    /// bleibt über Aushängen, Umbenennen und Vergrössern gleich.
    static func identifier(at root: URL) -> String? {
        // Eine frische URL: sie merkt sich sonst Werte eines früheren Volumes am selben Ort.
        try? URL(fileURLWithPath: root.path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    /// Ordner, in dem der Dienst fseventsd sein Protokoll der Änderungen führt.
    static let eventLogDirectoryName = ".fseventsd"
    /// Liegt diese Datei im Ordner, führt fseventsd auf dem Volume kein Protokoll.
    static let eventLogSwitchFileName = "no_log"

    /// Erster reservierter Name direkt unter `folder`, in fester Reihenfolge. Der Eintrag
    /// selbst wird nicht geöffnet, er darf also unlesbar sein.
    static func firstSystemName(in folder: URL) throws -> String? {
        try systemNames.intersection(FileManager.default.contentsOfDirectory(atPath: folder.path)).sorted().first
    }

    /// Schaltet das Protokoll von fseventsd auf einem frisch eingehängten Volume ab.
    ///
    /// Sonst legt der Dienst `.fseventsd` als root an, unlesbar für den Benutzer. Das gelingt
    /// nicht immer, der Dienst kann schneller sein. Deshalb ist es nur eine Vorsorge: wer die
    /// Wurzel eines Volumes liest, muss die Namen aus `systemNames` trotzdem auslassen.
    static func disableEventLog(at root: URL) {
        let directory = root.appendingPathComponent(eventLogDirectoryName, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        FileManager.default.createFile(
            atPath: directory.appendingPathComponent(eventLogSwitchFileName).path, contents: nil
        )
    }

    /// Name der Datei, in der Finder das eigene Icon eines gewöhnlichen Ordners ablegt.
    private static let folderIconFileName = "Icon\r"

    /// Grösste Kantenlänge der Bilder im Icon des Volumes, in Pixeln. Das Ordner-Icon des
    /// Systems bringt Bilder bis 1024 Pixel mit und ist 2.8 MB gross. Bis 512 Pixel sind es
    /// 0.6 MB, und so viel belegt das Icon in jedem Image.
    static let iconMaxPixels = 512

    /// Gibt dem Volume das Icon aus `icon`. Ohne das zeigt Finder den entsperrten Ordner als
    /// Laufwerk. Das Icon liegt im verschlüsselten Image und bleibt über das Aushängen erhalten.
    static func installIcon(_ icon: URL, at root: URL) throws {
        let target = root.appendingPathComponent(iconFileName)
        try? FileManager.default.removeItem(at: target)
        // Was sich nicht als Icon mit mehreren Bildern lesen lässt, wird unverändert kopiert.
        if !writeReducedIcon(from: icon, to: target) {
            try FileManager.default.copyItem(at: icon, to: target)
        }
        try FinderInfo.setHasCustomIcon(true, at: root)
    }

    /// Schreibt das Icon ohne die Bilder über `iconMaxPixels`. `false`, wenn das nicht geht.
    private static func writeReducedIcon(from icon: URL, to target: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(icon as CFURL, nil) else { return false }
        let images = (0 ..< CGImageSourceGetCount(source))
            .compactMap { CGImageSourceCreateImageAtIndex(source, $0, nil) }
            .filter { $0.width <= iconMaxPixels }
        guard !images.isEmpty,
              let destination = CGImageDestinationCreateWithURL(
                  target as CFURL, "com.apple.icns" as CFString, images.count, nil
              )
        else { return false }
        images.forEach { CGImageDestinationAddImage(destination, $0, nil) }
        return CGImageDestinationFinalize(destination)
    }

    /// Entfernt aus einer Kopie des Volumes alles, was nur zum Volume gehört.
    ///
    /// Die Marke für ein eigenes Icon steht danach genau dann, wenn der Ordner selbst eines mitbringt.
    static func stripSystemItems(from copy: URL) throws {
        let files = FileManager.default
        for name in systemNames {
            let item = copy.appendingPathComponent(name)
            if files.fileExists(atPath: item.path) {
                try files.removeItem(at: item)
            }
        }
        let hasOwnIcon = files.fileExists(atPath: copy.appendingPathComponent(folderIconFileName).path)
        try FinderInfo.setHasCustomIcon(hasOwnIcon, at: copy)
    }
}

/// Die 32 Byte Finder-Information eines Ordners, gespeichert als erweitertes Attribut.
enum FinderInfo {
    static let attributeName = "com.apple.FinderInfo"
    static let length = 32
    /// Die Finder-Flags stehen ab Byte 8. `kHasCustomIcon` ist 0x0400, also Bit 0x04 im ersten.
    private static let flagsOffset = 8
    private static let hasCustomIconBit: UInt8 = 0x04

    static func hasCustomIcon(at url: URL) -> Bool {
        read(at: url)[flagsOffset] & hasCustomIconBit != 0
    }

    static func setHasCustomIcon(_ enabled: Bool, at url: URL) throws {
        var info = read(at: url)
        if enabled {
            info[flagsOffset] |= hasCustomIconBit
        } else {
            info[flagsOffset] &= ~hasCustomIconBit
        }
        // Lauter Nullen heisst "keine Information". Das Attribut fällt dann ganz weg.
        let status = info.allSatisfy { $0 == 0 }
            ? removeIfPresent(at: url)
            : setxattr(url.path, attributeName, info, info.count, 0, 0)
        guard status == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    /// Fehlt das Attribut, sind es 32 Nullen.
    private static func read(at url: URL) -> [UInt8] {
        var info = [UInt8](repeating: 0, count: length)
        let count = getxattr(url.path, attributeName, &info, length, 0, 0)
        return count == length ? info : [UInt8](repeating: 0, count: length)
    }

    /// Dieselbe Information ohne die Marke für ein eigenes Icon. `nil`, wenn dann nichts mehr
    /// darin steht. Was nicht die feste Länge hat, bleibt, wie es ist.
    static func withoutCustomIcon(_ info: Data) -> Data? {
        guard info.count == length else { return info }
        var info = [UInt8](info)
        info[flagsOffset] &= ~hasCustomIconBit
        return info.allSatisfy { $0 == 0 } ? nil : Data(info)
    }

    private static func removeIfPresent(at url: URL) -> Int32 {
        let status = removexattr(url.path, attributeName, 0)
        return status != 0 && errno == ENOATTR ? 0 : status
    }
}
