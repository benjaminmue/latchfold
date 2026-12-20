import Foundation

/// Pfad, wie der Kernel ihn führt: ohne symbolische Links, also `/private/var` statt `/var`.
enum CanonicalPath {
    /// Fällt auf die bereinigte Schreibweise zurück, wenn es den Pfad nicht gibt.
    static func of(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else {
            return url.standardizedFileURL.path
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

enum MountTable {
    /// Ob an genau diesem Ordner ein Volume eingehängt ist.
    static func isMountpoint(_ url: URL) -> Bool {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return false }
        let mountedOn = withUnsafeBytes(of: &info.f_mntonname) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return mountedOn == CanonicalPath.of(url)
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

    /// Gibt dem Volume das Icon aus `icon`. Ohne das zeigt Finder den entsperrten Ordner als
    /// Laufwerk. Das Icon liegt im verschlüsselten Image und bleibt über das Aushängen erhalten.
    static func installIcon(_ icon: URL, at root: URL) throws {
        let target = root.appendingPathComponent(iconFileName)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: icon, to: target)
        try FinderInfo.setHasCustomIcon(true, at: root)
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

    private static func removeIfPresent(at url: URL) -> Int32 {
        let status = removexattr(url.path, attributeName, 0)
        return status != 0 && errno == ENOATTR ? 0 : status
    }
}
