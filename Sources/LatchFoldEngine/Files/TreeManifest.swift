import CryptoKit
import Foundation

/// Inhalt eines Ordnerbaums: jeder Eintrag mit Art, Grösse und auf Wunsch SHA-256.
///
/// Zwei Bäume gelten als gleich, wenn ihre Verzeichnisse gleich sind. Damit prüft LatchFold
/// eine Kopie, bevor das Original gelöscht wird.
struct TreeManifest: Equatable, Sendable {
    enum Entry: Equatable, Sendable {
        case directory
        /// `digest` ist `nil`, wenn nur gezählt und nicht gelesen wurde.
        case file(size: Int64, digest: Data?)
        case symbolicLink(destination: String)
        /// Sockets, Gerätedateien und Ähnliches. Verglichen wird nur, dass es sie gibt.
        case other
    }

    private static let chunkSize = 1 << 20

    /// Einträge nach Pfad relativ zur Wurzel.
    let entries: [String: Entry]

    var fileCount: Int {
        entries.values.count { if case .file = $0 { true } else { false } }
    }

    var totalBytes: Int64 {
        entries.values.reduce(0) { sum, entry in
            if case .file(let size, _) = entry { sum + size } else { sum }
        }
    }

    /// Liest den Baum unter `root`. Symbolischen Links wird nicht gefolgt.
    ///
    /// - Parameters:
    ///   - hashing: Dateien lesen und SHA-256 bilden. Ohne das werden nur Grössen erfasst.
    ///   - rootNamesToIgnore: Namen direkt unter der Wurzel, die samt Inhalt ausgelassen werden.
    static func scan(_ root: URL, hashing: Bool, ignoring rootNamesToIgnore: Set<String> = []) throws -> TreeManifest {
        let files = FileManager.default
        var entries: [String: Entry] = [:]
        for path in try files.subpathsOfDirectory(atPath: root.path) {
            let topLevelName = path.prefix { $0 != "/" }
            if rootNamesToIgnore.contains(String(topLevelName)) { continue }
            let url = root.appendingPathComponent(path)
            let attributes = try files.attributesOfItem(atPath: url.path)
            switch (attributes[.type] as? FileAttributeType, attributes[.size] as? NSNumber) {
            case (.typeDirectory, _):
                entries[path] = .directory
            case (.typeRegular, let size?):
                entries[path] = .file(size: size.int64Value, digest: hashing ? try digest(of: url) : nil)
            case (.typeSymbolicLink, _):
                entries[path] = .symbolicLink(destination: try files.destinationOfSymbolicLink(atPath: url.path))
            default:
                entries[path] = .other
            }
        }
        return TreeManifest(entries: entries)
    }

    /// Erster Pfad in fester Reihenfolge, der fehlt, überzählig ist oder abweicht.
    func firstDifference(from other: TreeManifest) -> String? {
        Set(entries.keys).union(other.entries.keys).sorted().first { entries[$0] != other.entries[$0] }
    }

    /// SHA-256 einer Datei, in Stücken gelesen, damit grosse Dateien den Speicher nicht füllen.
    static func digest(of file: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }
}
