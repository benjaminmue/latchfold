import Foundation
import LatchFoldCore

/// Die zwei Vorgänge, die Daten umziehen und deshalb ein Journal führen.
public enum VaultOperation: String, Codable, Sendable, CaseIterable {
    case lock
    case removeProtection
}

/// Ein laufender Vorgang. Enthält nur Pfade, nie einen Schlüssel.
///
/// Beide Vorgänge haben dieselbe Form: eine Kopie entsteht unter `staging`, wird geprüft, dann
/// nach `destination` umbenannt, und erst danach verschwindet `source`.
struct JournalEntry: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        /// Die Kopie ist noch nicht geprüft. Nach einem Absturz wird sie verworfen.
        case prepared
        /// Die Kopie ist geprüft und vollständig. Nach einem Absturz wird fertiggestellt.
        case committed
    }

    let id: UUID
    let operation: VaultOperation
    /// Was am Ende gelöscht wird: beim Sperren der Klartext-Ordner, beim Entschützen das Paket.
    let source: String
    /// Was am Ende dasteht: beim Sperren das Paket, beim Entschützen der Ordner.
    let destination: String
    /// Wo die Kopie entsteht: ein versteckter Nachbar des Pakets.
    let staging: String
    /// Wo das Image während des Vorgangs eingehängt ist.
    let mountpoint: String
    var phase: Phase

    /// Alle Pfade folgen aus Vorgang und Paket. Ein Journal mit anderen Pfaden ist nicht von
    /// LatchFold, siehe `isConsistent`.
    init(id: UUID = UUID(), operation: VaultOperation, package: VaultPackage, phase: Phase = .prepared) {
        let parent = package.url.deletingLastPathComponent()
        let packageName = package.url.lastPathComponent
        self.id = id
        self.operation = operation
        self.phase = phase
        switch operation {
        case .lock:
            let staging = parent.appendingPathComponent(".\(packageName)-locking", isDirectory: true)
            source = package.folder.path
            destination = package.url.path
            self.staging = staging.path
            mountpoint = staging.appendingPathComponent("mount", isDirectory: true).path
        case .removeProtection:
            source = package.url.path
            destination = package.folder.path
            staging = parent.appendingPathComponent(".\(packageName)-restoring", isDirectory: true).path
            mountpoint = package.url.appendingPathComponent("mount", isDirectory: true).path
        }
    }

    var sourceURL: URL { URL(fileURLWithPath: source) }
    var destinationURL: URL { URL(fileURLWithPath: destination) }
    var stagingURL: URL { URL(fileURLWithPath: staging) }
    var mountpointURL: URL { URL(fileURLWithPath: mountpoint) }

    /// Schutz vor einem veränderten Journal: die Wiederherstellung löscht Ordner, also nur an
    /// Pfaden, die LatchFold selbst so gewählt hätte.
    var isConsistent: Bool {
        let packageURL = operation == .lock ? destinationURL : sourceURL
        guard let package = try? VaultPackage(url: packageURL) else { return false }
        return self == JournalEntry(id: id, operation: operation, package: package, phase: phase)
    }
}

/// Ablage der Journale: eine Datei je Vorgang.
struct VaultJournal: Sendable {
    /// Obergrenze für eine Journal-Datei: vier Pfade und ein paar Felder.
    static let maximumEntryBytes = 64 << 10

    let directory: URL

    func file(for entry: JournalEntry) -> URL {
        directory.appendingPathComponent("\(entry.id.uuidString).json")
    }

    func write(_ entry: JournalEntry) throws {
        try FileBlobStore(url: file(for: entry)).storeBlob(JSONEncoder().encode(entry))
    }

    func remove(_ entry: JournalEntry) throws {
        try FileManager.default.removeItem(at: file(for: entry))
    }

    /// Liest ein Journal. Wie jede Datei, die LatchFold wieder einliest, nur als gewöhnliche
    /// Datei und nur bis zu einer festen Grösse.
    func read(_ file: URL) throws -> JournalEntry {
        guard let data = try FileBlobStore(url: file, maximumBytes: Self.maximumEntryBytes).loadBlob() else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return try JSONDecoder().decode(JournalEntry.self, from: data)
    }

    /// Alle Journal-Dateien in fester Reihenfolge. Leer, wenn es den Ordner noch nicht gibt.
    func pendingFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
