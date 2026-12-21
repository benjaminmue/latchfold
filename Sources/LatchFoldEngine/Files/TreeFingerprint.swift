import CryptoKit
import Foundation

/// Zustand eines Ordnerbaums, ohne eine Datei zu öffnen.
///
/// Erfasst wird die Wurzel als Volume und Dateinummer und je Eintrag darunter ein Prüfwert
/// über Pfad, Art und Rechte, Besitzer, Flags, Dateinummer und Zugriffsliste (ACL). Bei allem
/// ausser Ordnern kommen Grösse und die Änderungszeit von Inhalt und Metadaten dazu, bei Ordnern
/// ihre erweiterten Attribute. Der Pfad zählt Byte für Byte: ein Name, der von der
/// zusammengesetzten Schreibweise eines Umlauts in die zerlegte wechselt, ist umbenannt.
/// Zwei gleiche Werte heissen: nichts kam dazu, nichts verschwand, nichts wurde
/// geschrieben, umbenannt oder ersetzt. Damit erkennt das Sperren, ob sich das Original
/// geändert hat, seit die Kopie begann.
///
/// Bewusst nicht erfasst:
/// - Finders `.DS_Store`. Die Datei hält Fensterlage und Symbolgrösse, Finder schreibt sie,
///   sobald ein Fenster des Ordners offen ist. Sie wird kopiert und gelöscht wie jede andere,
///   zählt aber nicht als Änderung. Erkannt wird sie am Namen: eine gewöhnliche Datei namens
///   `.DS_Store` bis `viewMetadataMaximumBytes`. Eine grössere zählt wie jede andere Datei.
/// - Grösse und Zeiten von Ordnern. Sie ändern sich, wenn Finder eine `.DS_Store` anlegt
///   oder ersetzt. Was in einem Ordner dazukommt, verschwindet oder umbenannt wird, zeigt
///   sich an den Einträgen selbst. Rechte, Besitzer, Flags, ACL und erweiterte Attribute
///   eines Ordners zählen.
/// - Der Name der Wurzel, damit der Wert ein Umbenennen des Ordners übersteht.
///
/// Lücke: ein Programm, das eine Datei nur in den Speicher eingeblendet hat, schreibt, ohne
/// dass sich die Zeiten sofort ändern.
struct TreeFingerprint: Equatable, Sendable {
    /// Finders Ansichtsdaten, siehe oben.
    static let viewMetadataName = ".DS_Store"
    /// Finders Dateien haben einige Kilobyte. Was grösser ist als 1 MiB, gilt nicht als seine.
    static let viewMetadataMaximumBytes: Int64 = 1 << 20

    /// Ob ein Eintrag dieses Namens, dieser Art und Grösse als Finders Ansichtsdatei gilt.
    static func isViewMetadata(name: String, isRegularFile: Bool, size: Int64) -> Bool {
        isRegularFile && name == viewMetadataName && size <= viewMetadataMaximumBytes
    }
    private static let magic = Data("LFTF1\n".utf8)
    private static let wordsPerEntry = SHA256.byteCount / MemoryLayout<UInt64>.size

    /// Prüfwert eines Eintrags: SHA-256 über seine Felder.
    struct Entry: Hashable, Sendable {
        let words: [UInt64]

        init(fields: [String]) {
            // NUL kommt in keinem Pfad vor und trennt deshalb eindeutig.
            self.init(bytes: Data(SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8))))
        }

        fileprivate init(bytes: Data) {
            words = bytes.withUnsafeBytes { raw in
                (0 ..< TreeFingerprint.wordsPerEntry).map {
                    raw.loadUnaligned(fromByteOffset: $0 * MemoryLayout<UInt64>.size, as: UInt64.self)
                }
            }
        }
    }

    /// Volume der Wurzel.
    let device: UInt64
    /// Dateinummer der Wurzel. Bleibt beim Umbenennen gleich, ein anderer Ordner hat eine andere.
    let inode: UInt64
    let entries: Set<Entry>

    /// Wirft, wenn `root` kein gewöhnlicher Ordner ist oder sich ein Eintrag nicht lesen lässt.
    /// Einem symbolischen Link wird nirgends gefolgt, auch nicht an der Wurzel.
    static func scan(_ root: URL) throws -> TreeFingerprint {
        let rootStatus = try status(of: root.path)
        guard rootStatus.st_mode & S_IFMT == S_IFDIR else {
            throw CocoaError(.fileReadUnknown)
        }
        var entries = Set<Entry>()
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let absolute = root.appendingPathComponent(path).path
            let status = try status(of: absolute)
            let kind = status.st_mode & S_IFMT
            let name = (path as NSString).lastPathComponent
            if isViewMetadata(name: name, isRegularFile: kind == S_IFREG, size: status.st_size) { continue }
            var fields = [
                path, String(status.st_mode), String(status.st_uid), String(status.st_gid),
                String(status.st_flags), String(status.st_ino), accessControlList(of: absolute),
            ]
            if kind == S_IFDIR {
                fields.append(try attributes(of: absolute).base64EncodedString())
            } else {
                fields += [
                    String(status.st_size),
                    "\(status.st_mtimespec.tv_sec).\(status.st_mtimespec.tv_nsec)",
                    "\(status.st_ctimespec.tv_sec).\(status.st_ctimespec.tv_nsec)",
                ]
            }
            entries.insert(Entry(fields: fields))
        }
        return TreeFingerprint(device: UInt64(truncatingIfNeeded: rootStatus.st_dev), inode: rootStatus.st_ino, entries: entries)
    }

    /// Ob `present` derselbe Ordner ist und nichts enthält, was hier nicht genau so vermerkt
    /// ist. Fehlen darf etwas: so sieht ein Original aus, dessen Löschen unterbrochen wurde.
    func covers(_ present: TreeFingerprint) -> Bool {
        device == present.device && inode == present.inode && present.entries.isSubset(of: entries)
    }

    /// Feste Form für die Ablage: Kennung, Wurzel, dann die Prüfwerte in sortierter Folge.
    var encoded: Data {
        var data = Self.magic
        let sorted = entries.map(\.words).sorted { $0.lexicographicallyPrecedes($1) }
        for word in [device, inode] + sorted.joined() {
            withUnsafeBytes(of: word) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// SHA-256 über `encoded`. Steht im authentifizierten Journal und bindet die Ablage daran.
    var digest: Data {
        Data(SHA256.hash(data: encoded))
    }

    /// `nil`, wenn `encoded` nicht die feste Form hat.
    init?(encoded: Data) {
        let wordSize = MemoryLayout<UInt64>.size
        let body = Data(encoded.dropFirst(Self.magic.count))
        guard encoded.starts(with: Self.magic), body.count >= 2 * wordSize,
              (body.count - 2 * wordSize) % SHA256.byteCount == 0
        else { return nil }
        let root = Entry(bytes: body.prefix(2 * wordSize) + Data(count: SHA256.byteCount - 2 * wordSize))
        device = root.words[0]
        inode = root.words[1]
        entries = Set(stride(from: 2 * wordSize, to: body.count, by: SHA256.byteCount).map {
            Entry(bytes: body.subdata(in: $0 ..< $0 + SHA256.byteCount))
        })
    }

    private init(device: UInt64, inode: UInt64, entries: Set<Entry>) {
        self.device = device
        self.inode = inode
        self.entries = entries
    }

    /// Namen und Werte aller erweiterten Attribute, in sortierter Folge und eindeutig getrennt.
    private static func attributes(of path: String) throws -> Data {
        var names = [CChar](repeating: 0, count: max(try check(listxattr(path, nil, 0, XATTR_NOFOLLOW)), 1))
        let length = try check(listxattr(path, &names, names.count, XATTR_NOFOLLOW))
        var result = Data()
        for name in names.prefix(length).split(separator: 0).map({ String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }).sorted() {
            var value = [UInt8](repeating: 0, count: max(try check(getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)), 1))
            let size = try check(getxattr(path, name, &value, value.count, 0, XATTR_NOFOLLOW))
            result += Data("\(name)\u{0}\(size)\u{0}".utf8) + value.prefix(size)
        }
        return result
    }

    /// Die Zugriffsliste eines Eintrags in der festen Form des Systems (`acl_copy_ext`), ohne
    /// Namen nachzuschlagen. `-` steht für: keine Liste. Eine leere Liste ist etwas anderes.
    /// Einem symbolischen Link wird nicht gefolgt.
    private static func accessControlList(of path: String) -> String {
        guard let list = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return "-" }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        var external = [UInt8](repeating: 0, count: max(acl_size(list), 0))
        let length = acl_copy_ext(&external, list, external.count)
        return "acl:" + Data(external.prefix(max(length, 0))).base64EncodedString()
    }

    private static func check(_ result: Int) throws -> Int {
        guard result >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return result
    }

    private static func status(of path: String) throws -> stat {
        var status = stat()
        _ = try check(Int(lstat(path, &status)))
        return status
    }
}
