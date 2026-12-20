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
        // Eine URL merkt sich einmal gelesene Werte. Nach dem Vergrössern eines Images oder dem
        // Einhängen an derselben Stelle wären sie veraltet.
        var url = url
        url.removeAllCachedResourceValues()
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

    /// Kleinstes Fassungsvermögen eines Images. Die Verwaltungsdaten von APFS wachsen mit dem
    /// Fassungsvermögen, auch im leeren Image. Gemessen mit `diskutil image`: rund 3.5 MB bei
    /// 16 GiB, 8 bis 11 MB bei 64 bis 100 GiB, 18 MB bei 1 TB.
    static let minimumImageCapacityBytes: Int64 = 16 << 30

    /// Fassungsvermögen eines neuen Images: das Doppelte des Bedarfs, mindestens
    /// `minimumImageCapacityBytes`, höchstens die Disk selbst. Ein Sparse Bundle belegt nur, was
    /// darin liegt. Wird es später eng, wächst das Image beim Entsperren, siehe `grownCapacity`.
    static func imageCapacity(holdingBytes contentBytes: Int64, on volume: VolumeSpace) -> Int64 {
        let required = forImage(holdingBytes: contentBytes)
        return max(required, min(max(minimumImageCapacityBytes, 2 * required), volume.totalBytes))
    }

    /// Neues Fassungsvermögen für ein Image, das mehr als zur Hälfte gefüllt ist: das Doppelte,
    /// höchstens die Disk, auf der das Paket liegt. `nil`, wenn nichts zu tun ist.
    static func grownCapacity(of image: VolumeSpace, on host: VolumeSpace) -> Int64? {
        guard image.availableBytes < image.totalBytes / 2 else { return nil }
        let grown = min(2 * image.totalBytes, host.totalBytes)
        return grown > image.totalBytes ? grown : nil
    }

    static func require(_ requiredBytes: Int64, on volume: VolumeSpace) throws {
        guard volume.availableBytes >= requiredBytes else {
            throw VaultError.insufficientSpace(requiredBytes: requiredBytes, availableBytes: volume.availableBytes)
        }
    }
}
