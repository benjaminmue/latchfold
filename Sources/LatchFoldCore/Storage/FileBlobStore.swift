import Foundation

public enum BlobStoreError: Error, Equatable, Sendable {
    /// Am Pfad liegt keine gewöhnliche Datei: ein symbolischer Link, ein Ordner, eine FIFO
    /// oder eine Gerätedatei.
    case notARegularFile
    /// Die Datei ist grösser, als ihr Zweck erlaubt.
    case tooLarge(bytes: Int64, maximumBytes: Int)
}

/// Eine Datei, die immer als Ganzes ersetzt wird.
///
/// Geschrieben wird in eine Nachbardatei mit Rechten 0600, dann per `rename` getauscht.
/// Ein Leser sieht damit den alten oder den neuen Inhalt, nie einen halben.
///
/// Gelesen wird nur eine gewöhnliche Datei bis zu einer festen Grösse. Der Header eines Pakets
/// kommt von überall her, auch aus einem Download: ein symbolischer Link auf `/dev/zero` oder
/// eine riesige Datei an seiner Stelle soll die App weder aufhängen noch ihren Speicher füllen.
public struct FileBlobStore: ConfigurationBlobStore, Equatable {
    /// Obergrenze für die Konfiguration. Sie wächst mit der Zahl der Ordner, um rund ein
    /// Kilobyte je Ordner.
    public static let defaultMaximumBytes = 16 << 20

    public let url: URL
    public let maximumBytes: Int

    public init(url: URL, maximumBytes: Int = FileBlobStore.defaultMaximumBytes) {
        self.url = url
        self.maximumBytes = maximumBytes
    }

    /// `nil`, wenn die Datei nicht existiert.
    public func loadBlob() throws -> Data? {
        // O_NOFOLLOW weist einen symbolischen Link ab, O_NONBLOCK hält das Öffnen einer FIFO
        // nicht an. Geprüft wird danach am offenen Deskriptor, nicht noch einmal am Pfad.
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            switch errno {
            case ENOENT: return nil
            case ELOOP: throw BlobStoreError.notARegularFile
            default: throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            throw BlobStoreError.notARegularFile
        }
        guard status.st_size <= maximumBytes else {
            throw BlobStoreError.tooLarge(bytes: Int64(status.st_size), maximumBytes: maximumBytes)
        }
        // Höchstens die Obergrenze, auch wenn die Datei zwischen Prüfung und Lesen wächst.
        return try handle.read(upToCount: maximumBytes) ?? Data()
    }

    /// Legt fehlende Ordner mit Rechten 0700 an.
    public func storeBlob(_ blob: Data) throws {
        let files = FileManager.default
        let directory = url.deletingLastPathComponent()
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard files.createFile(atPath: temporary.path, contents: blob, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temporary.path, url.path) == 0 else {
            let failure = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            try? files.removeItem(at: temporary)
            throw failure
        }
    }
}
