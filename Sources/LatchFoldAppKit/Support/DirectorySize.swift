import Foundation

enum DirectorySize {
    /// Platz, den die Dateien unter einem Ordner auf der Disk belegen. 0, wenn er fehlt.
    ///
    /// Gezählt wird der belegte Platz, nicht die Länge der Dateien: die Bänder eines Sparse
    /// Bundles sind Dateien mit Lücken und wären der Länge nach um ein Mehrfaches zu gross.
    static func bytes(at directory: URL) -> Int64 {
        let paths = (try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? []
        return paths.reduce(0) { $0 + allocatedSize(at: directory.appendingPathComponent($1)) }
    }

    /// Belegter Platz einer gewöhnlichen Datei. Ordner und Links zählen nicht.
    private static func allocatedSize(at url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey])
        guard values?.isRegularFile == true, let size = values?.totalFileAllocatedSize else { return 0 }
        return Int64(size)
    }
}
