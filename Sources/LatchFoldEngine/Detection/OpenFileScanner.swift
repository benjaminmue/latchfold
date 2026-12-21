import Darwin
import Foundation
import LatchFoldCore

/// Welche Prozesse etwas in einem Ordner offen halten.
public struct OpenFilesReport: Equatable, Sendable {
    /// Namen der Prozesse, sortiert und ohne Doppelte.
    public let processNames: [String]

    public init(processNames: [String]) {
        self.processNames = processNames
    }

    /// Der Wert für `AutoLockEvent.openFilesChecked`.
    public var hasOpenFiles: Bool {
        !processNames.isEmpty
    }
}

/// Welche offenen Dateien zählen.
enum OpenFileAccess: Sendable {
    /// Jede geöffnete Datei. Für die automatische Sperre: eine Datei, die in einem Programm
    /// zum Lesen offen ist, heisst, dass jemand mit dem Ordner arbeitet.
    case any
    /// Nur zum Schreiben geöffnete Dateien. Für das Sperren: wer nur liest, etwa Spotlight,
    /// die Vorschau oder Finder, verändert nichts und hält deshalb nichts auf.
    case writing
}

/// Sucht über libproc nach Prozessen, die eine Datei unter einem Ordner geöffnet oder ihr
/// Arbeitsverzeichnis darin haben. Braucht keine Admin-Rechte und dauert rund 15 ms.
///
/// Das Arbeitsverzeichnis zählt bei jeder Auswahl: ein Programm, das im Ordner steht, legt
/// mit einem relativen Pfad dort Dateien an, auch nachdem der Ordner umbenannt wurde.
///
/// Lücken: Prozesse anderer Benutzer sind nicht einsehbar, und eine nur noch in den Speicher
/// eingeblendete Datei ohne offenen Deskriptor fällt nicht auf. Das letzte Wort hat deshalb
/// das Aushängen, das in beiden Fällen scheitert.
public enum OpenFileScanner {
    /// Der Wert von `fi_openflags` für einen zum Schreiben geöffneten Deskriptor (`FWRITE` aus
    /// `sys/fcntl.h`, das Swift nicht als Konstante sieht).
    private static let openedForWriting: UInt32 = 0x2

    /// Jede offene Datei zählt, siehe `OpenFileAccess.any`.
    public static func scan(below folder: URL) -> OpenFilesReport {
        scan(below: folder, access: .any)
    }

    /// Nur zum Schreiben geöffnete Dateien zählen, siehe `OpenFileAccess.writing`.
    public static func scanWriters(below folder: URL) -> OpenFilesReport {
        scan(below: folder, access: .writing)
    }

    static func scan(below folder: URL, access: OpenFileAccess) -> OpenFilesReport {
        let root = FolderPath.resolved(folder)
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let holders = processIdentifiers().filter { pid in
            paths(heldBy: pid, access: access).contains { $0 == root || $0.hasPrefix(prefix) }
        }
        return OpenFilesReport(processNames: Set(holders.map(name(of:))).sorted())
    }

    static func processIdentifiers() -> [pid_t] {
        // Reserve, falls zwischen den beiden Aufrufen Prozesse dazukommen.
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        return pids.prefix(max(count, 0)).filter { $0 > 0 }
    }

    /// Arbeitsverzeichnis und geöffnete Dateien eines Prozesses. Leer, wenn der Prozess nicht
    /// einsehbar ist.
    static func paths(heldBy pid: pid_t, access: OpenFileAccess = .any) -> [String] {
        var vnodes = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnodes, size) == size else { return [] }
        return [string(from: &vnodes.pvi_cdir.vip_path)] + openFilePaths(of: pid, access: access)
    }

    private static func openFilePaths(of pid: pid_t, access: OpenFileAccess) -> [String] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return [] }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * stride))
        return descriptors.prefix(max(Int(used), 0) / stride)
            .filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) }
            .compactMap { path(ofDescriptor: $0.proc_fd, in: pid, access: access) }
    }

    private static func path(ofDescriptor descriptor: Int32, in pid: pid_t, access: OpenFileAccess) -> String? {
        var info = vnode_fdinfowithpath()
        let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &info, size) == size,
              access == .any || info.pfi.fi_openflags & openedForWriting != 0
        else { return nil }
        return string(from: &info.pvip.vip_path)
    }

    /// Name der ausführbaren Datei, ersatzweise die Prozessnummer.
    static func name(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "pid \(pid)" }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(fileURLWithPath: path).lastPathComponent
    }

    /// Liest einen nullterminierten Pfad aus dem festen Feld einer libproc-Struktur.
    private static func string<Field>(from field: inout Field) -> String {
        withUnsafeBytes(of: &field) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
