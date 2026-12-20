import Foundation

enum DirectorySize {
    /// Summe der Dateigrössen unter einem Ordner. 0, wenn er fehlt.
    static func bytes(at directory: URL) -> Int64 {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? []
        return paths.reduce(0) { $0 + fileSize(at: directory.appendingPathComponent($1)) }
    }

    /// Grösse einer gewöhnlichen Datei. Ordner und Links zählen nicht.
    private static func fileSize(at url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber
        else { return 0 }
        return size.int64Value
    }
}
