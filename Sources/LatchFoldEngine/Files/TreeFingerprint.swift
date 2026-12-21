import CryptoKit
import Foundation

/// Zustand eines Ordnerbaums in einem Wert, ohne eine Datei zu öffnen.
///
/// Erfasst wird je Eintrag unter der Wurzel: Pfad, Art und Rechte, Besitzer, Grösse,
/// Änderungszeit von Inhalt und Metadaten und die Dateinummer. Zwei gleiche Werte heissen:
/// nichts kam dazu, nichts verschwand, nichts wurde geschrieben, umbenannt oder ersetzt. Damit
/// erkennt das Sperren, ob sich das Original geändert hat, seit die Kopie begann.
///
/// Die Wurzel selbst zählt nicht mit, damit der Wert ein Umbenennen des Ordners übersteht.
/// Lücke: ein Programm, das eine Datei nur in den Speicher eingeblendet hat, schreibt, ohne
/// dass sich die Zeiten sofort ändern.
enum TreeFingerprint {
    /// Wirft, wenn `root` kein gewöhnlicher Ordner ist oder sich ein Eintrag nicht lesen lässt.
    /// Einem symbolischen Link wird nirgends gefolgt, auch nicht an der Wurzel.
    static func scan(_ root: URL) throws -> Data {
        guard try status(of: root.path).st_mode & S_IFMT == S_IFDIR else {
            throw CocoaError(.fileReadUnknown)
        }
        var hasher = SHA256()
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted() {
            let status = try status(of: root.appendingPathComponent(path).path)
            let fields: [String] = [
                path, String(status.st_mode), String(status.st_uid), String(status.st_gid), String(status.st_flags),
                String(status.st_size), String(status.st_ino),
                "\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)",
                "\(status.st_ctimespec.tv_sec).\(status.st_ctimespec.tv_nsec)",
            ]
            // NUL kommt in keinem Pfad vor und trennt deshalb eindeutig.
            hasher.update(data: Data((fields.joined(separator: "\u{0}") + "\u{0}\u{0}").utf8))
        }
        return Data(hasher.finalize())
    }

    private static func status(of path: String) throws -> stat {
        var status = stat()
        guard lstat(path, &status) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return status
    }
}
