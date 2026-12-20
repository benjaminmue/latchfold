import Foundation

/// Eine Datei, die immer als Ganzes ersetzt wird.
///
/// Geschrieben wird in eine Nachbardatei mit Rechten 0600, dann per `rename` getauscht.
/// Ein Leser sieht damit den alten oder den neuen Inhalt, nie einen halben.
public struct FileBlobStore: ConfigurationBlobStore, Equatable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `nil`, wenn die Datei nicht existiert.
    public func loadBlob() throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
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
