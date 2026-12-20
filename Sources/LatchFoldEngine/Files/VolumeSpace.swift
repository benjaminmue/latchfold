import Foundation

/// Platz auf dem Volume, das einen Pfad enthält.
public struct VolumeSpace: Equatable, Sendable {
    public let availableBytes: Int64
    public let totalBytes: Int64

    public init(availableBytes: Int64, totalBytes: Int64) {
        self.availableBytes = availableBytes
        self.totalBytes = totalBytes
    }
}

/// Hinter einem Protokoll, damit sich eine volle Disk ohne volle Disk prüfen lässt.
public protocol VolumeSpaceProviding: Sendable {
    func space(at url: URL) throws -> VolumeSpace
}

/// Fragt das Dateisystem.
public struct SystemVolumeSpace: VolumeSpaceProviding {
    public init() {}

    public func space(at url: URL) throws -> VolumeSpace {
        let values = try url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        guard let available = values.volumeAvailableCapacity, let total = values.volumeTotalCapacity else {
            throw CocoaError(.fileReadUnknown)
        }
        return VolumeSpace(availableBytes: Int64(available), totalBytes: Int64(total))
    }
}

/// Wie viel Platz ein Vorgang verlangt.
enum SpaceRequirement {
    /// Platz, den ein leeres Sparse Bundle mit APFS-Volume belegt. Gemessen: 5 bis 33 MB.
    static let imageOverheadBytes: Int64 = 64 << 20

    /// Grösse des Inhalts plus zehn Prozent Reserve.
    static func forCopy(ofBytes contentBytes: Int64) -> Int64 {
        contentBytes + contentBytes / 10
    }

    /// Wie `forCopy`, dazu das Image selbst.
    static func forImage(holdingBytes contentBytes: Int64) -> Int64 {
        forCopy(ofBytes: contentBytes) + imageOverheadBytes
    }

    /// Fassungsvermögen des Images. Ein Sparse Bundle belegt nur, was darin liegt. Die Grenze
    /// ist deshalb die Disk selbst, damit der Ordner nach dem Entsperren weiter wachsen kann.
    static func imageCapacity(holdingBytes contentBytes: Int64, on volume: VolumeSpace) -> Int64 {
        max(volume.totalBytes, forImage(holdingBytes: contentBytes))
    }

    static func require(_ requiredBytes: Int64, on volume: VolumeSpace) throws {
        guard volume.availableBytes >= requiredBytes else {
            throw VaultError.insufficientSpace(requiredBytes: requiredBytes, availableBytes: volume.availableBytes)
        }
    }
}
