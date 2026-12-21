import CryptoKit
import Foundation
import LatchFoldCore

/// Die zwei Vorgänge, die Daten umziehen und deshalb ein Journal führen.
public enum VaultOperation: String, Codable, Sendable, CaseIterable {
    case lock
    case removeProtection
}

/// Ein laufender Vorgang. Enthält nur Pfade und Prüfwerte, nie einen Schlüssel.
///
/// Beide Vorgänge haben dieselbe Form: eine Kopie entsteht unter `staging`, wird geprüft, dann
/// nach `destination` umbenannt, und erst danach verschwindet `source`.
struct JournalEntry: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        /// Die Kopie ist noch nicht geprüft. Nach einem Absturz wird sie verworfen.
        case prepared
        /// Die Kopie ist geprüft und vollständig. Nach einem Absturz wird fertiggestellt, ausser
        /// das Original hat sich seither geändert: dann verschwindet die Kopie, nicht das Original.
        case committed
        /// Das Löschen des Originals kann begonnen haben. Nach einem Absturz wird zu Ende
        /// gelöscht, beim Sperren aber nur, wenn alles, was vom Original noch da ist, genau so
        /// im vermerkten Zustand steht. Sonst bleibt alles stehen, auch das Journal.
        case discarding
    }

    let id: UUID
    /// Zufällige Kennung, mit der LatchFold den Ordner der Kopie markiert, siehe `OperationMarker`.
    let marker: UUID
    let operation: VaultOperation
    /// Was am Ende gelöscht wird: beim Sperren der Klartext-Ordner, beim Entschützen das Paket.
    let source: String
    /// Was am Ende dasteht: beim Sperren das Paket, beim Entschützen der Ordner.
    let destination: String
    /// Wo die Kopie entsteht: ein versteckter Nachbar des Pakets.
    let staging: String
    /// Wo das Image während des Vorgangs eingehängt ist.
    let mountpoint: String
    /// Name des Ordners in der Schreibweise, die auf der Disk stand, siehe `ExactName`. Die
    /// Pfade oben führen ihn so, wie `URL` ihn schreibt. Ordner und Paket bekommen am Ende
    /// wieder diese Schreibweise.
    let folderName: String
    var phase: Phase
    /// Nur beim Sperren, ab `committed`: Prüfwert über den Zustand des Originals unmittelbar
    /// vor dem Kopieren (`TreeFingerprint.digest`). Der Zustand selbst liegt neben dem Journal,
    /// siehe `VaultJournal.fingerprint(of:)`. Gelöscht wird das Original nur, wenn es noch so
    /// aussieht.
    var sourceFingerprint: Data?
    /// Nur beim Entschützen, ab `committed`: Rechte und Zugriffsliste, die der Ordner am Ende
    /// bekommt. Sie stehen hier und nicht schon an der Kopie, weil sie auch LatchFold am
    /// Schreiben hindern können, und weil das Image, aus dem sie stammen, am Ende gelöscht ist.
    var restoredAccess: RootAttributes.Access?

    /// Alle Pfade folgen aus Vorgang und Paket. Ein Journal mit anderen Pfaden ist nicht von
    /// LatchFold, siehe `isConsistent`.
    init(
        id: UUID = UUID(),
        marker: UUID = UUID(),
        operation: VaultOperation,
        package: VaultPackage,
        folderName: String? = nil,
        phase: Phase = .prepared,
        sourceFingerprint: Data? = nil,
        restoredAccess: RootAttributes.Access? = nil
    ) {
        let parent = package.url.deletingLastPathComponent()
        let packageName = package.url.lastPathComponent
        self.id = id
        self.marker = marker
        self.operation = operation
        self.folderName = folderName ?? package.displayName
        self.phase = phase
        self.sourceFingerprint = sourceFingerprint
        self.restoredAccess = restoredAccess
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

    /// Nur beim Sperren: wohin das Original rückt, bevor es gelöscht wird. Ein versteckter
    /// Nachbar, damit ein Programm, das über den alten Pfad schreibt, einen Fehler bekommt,
    /// statt in einen Ordner zu schreiben, der gleich verschwindet.
    var retiredSourceURL: URL {
        let package = destinationURL
        return package.deletingLastPathComponent()
            .appendingPathComponent(".\(package.lastPathComponent)-original", isDirectory: true)
    }

    /// Name dessen, was am Ende dasteht, in der Schreibweise des Originals.
    var destinationName: String {
        operation == .lock ? folderName + "." + VaultPackage.pathExtension : folderName
    }

    /// Was beim Fertigstellen gelöscht wird: das zur Seite gerückte Original oder das Paket.
    var doomedURL: URL {
        operation == .lock ? retiredSourceURL : sourceURL
    }

    /// Schutz vor einem veränderten Journal: die Wiederherstellung löscht Ordner, also nur an
    /// Pfaden, die LatchFold selbst so gewählt hätte. Ein geprüftes Sperren nennt ausserdem
    /// den Zustand des Originals, ohne den es nicht gelöscht werden darf. Der vermerkte Name
    /// ist der des Ordners, höchstens in anderer Schreibweise.
    var isConsistent: Bool {
        let packageURL = operation == .lock ? destinationURL : sourceURL
        guard let package = try? VaultPackage(url: packageURL) else { return false }
        let expected = JournalEntry(
            id: id, marker: marker, operation: operation, package: package,
            folderName: folderName, phase: phase, sourceFingerprint: sourceFingerprint,
            restoredAccess: restoredAccess
        )
        return self == expected && folderName == package.displayName && (operation != .lock || phase == .prepared || sourceFingerprint != nil)
    }
}

/// Ablage der Journale: eine Datei je Vorgang.
///
/// Jede Datei trägt einen HMAC-SHA256 über ihren Inhalt. Der Schlüssel dazu liegt wie der
/// Schlüssel der Konfiguration: zufällig, gewickelt an einen Schlüssel der Secure Enclave. Ein
/// Journal, das jemand hingelegt oder verändert hat, wird damit abgewiesen, und die
/// Wiederherstellung rührt dann nichts an. Dieselbe ehrliche Grenze wie bei der Konfiguration:
/// ein Programm des Benutzers, das den gewickelten Schlüssel liest, kann ihn auf diesem Mac
/// ebenfalls auspacken. Es könnte die Ordner aber auch direkt löschen.
struct VaultJournal: Sendable {
    /// Obergrenze für eine Journal-Datei: vier Pfade und ein paar Felder.
    static let maximumEntryBytes = 64 << 10
    static let keyLength = SymmetricKeySize.bits256.bitCount / 8
    /// Trennt den Prüfwert eines Journals von jedem anderen Gebrauch desselben Schlüssels.
    private static let domain = Data("latchfold.journal.v1".utf8)

    /// Eine Journal-Datei: der Eintrag als JSON und der Prüfwert über genau diese Bytes.
    private struct Envelope: Codable {
        let entry: Data
        let mac: Data
    }

    let directory: URL
    let keys: any ConfigurationKeyStore

    func file(for entry: JournalEntry) -> URL {
        directory.appendingPathComponent("\(entry.id.uuidString).json")
    }

    /// Erzeugt beim ersten Mal den Schlüssel.
    func write(_ entry: JournalEntry) throws {
        let key: SymmetricKey
        if let existing = try storedKey() {
            key = existing
        } else {
            key = SymmetricKey(size: .bits256)
            try keys.storeKey(key.withUnsafeBytes { Data($0) })
        }
        let payload = try JSONEncoder().encode(entry)
        let mac = Data(HMAC<SHA256>.authenticationCode(for: Self.domain + payload, using: key))
        try FileBlobStore(url: file(for: entry)).storeBlob(JSONEncoder().encode(Envelope(entry: payload, mac: mac)))
    }

    /// Entfernt das Journal und den dazu abgelegten Zustand des Originals.
    func remove(_ entry: JournalEntry) throws {
        try FileManager.default.removeItem(at: file(for: entry))
        try? FileManager.default.removeItem(at: fingerprintFile(for: entry))
    }

    /// Wo der Zustand des Originals liegt. Eine eigene Datei, weil sie mit der Zahl der
    /// Einträge wächst: 32 Bytes je Datei und Ordner.
    func fingerprintFile(for entry: JournalEntry) -> URL {
        directory.appendingPathComponent("\(entry.id.uuidString).fingerprint")
    }

    /// Vor dem Journal schreiben, das den Prüfwert dazu nennt.
    func storeFingerprint(_ fingerprint: TreeFingerprint, for entry: JournalEntry) throws {
        try FileBlobStore(url: fingerprintFile(for: entry), maximumBytes: .max).storeBlob(fingerprint.encoded)
    }

    /// Der Zustand des Originals vor dem Kopieren. Authentifiziert über das Journal: die Datei
    /// zählt nur, wenn ihr SHA-256 der im Journal vermerkte ist.
    ///
    /// Wirft `VaultError.journalUnauthenticated`, wenn sie fehlt oder nicht zum Journal passt.
    func fingerprint(of entry: JournalEntry) throws -> TreeFingerprint {
        let file = fingerprintFile(for: entry)
        guard let data = try FileBlobStore(url: file, maximumBytes: .max).loadBlob(),
              Data(SHA256.hash(data: data)) == entry.sourceFingerprint,
              let fingerprint = TreeFingerprint(encoded: data)
        else {
            throw VaultError.journalUnauthenticated(file.path)
        }
        return fingerprint
    }

    /// Liest ein Journal. Wie jede Datei, die LatchFold wieder einliest, nur als gewöhnliche
    /// Datei und nur bis zu einer festen Grösse.
    ///
    /// Wirft `VaultError.journalUnauthenticated`, wenn der Prüfwert fehlt oder nicht stimmt:
    /// bei einem fremden oder veränderten Journal, bei einem aus einer Version ohne Prüfwert,
    /// und wenn es den Schlüssel nicht gibt.
    func read(_ file: URL) throws -> JournalEntry {
        guard let data = try FileBlobStore(url: file, maximumBytes: Self.maximumEntryBytes).loadBlob() else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let key = try storedKey(),
              HMAC<SHA256>.isValidAuthenticationCode(envelope.mac, authenticating: Self.domain + envelope.entry, using: key)
        else {
            throw VaultError.journalUnauthenticated(file.path)
        }
        return try JSONDecoder().decode(JournalEntry.self, from: envelope.entry)
    }

    /// `nil`, wenn es noch keinen Schlüssel gibt. Ein Schlüssel falscher Länge ist keiner: mit
    /// einem leeren liesse sich jeder Prüfwert nachrechnen.
    private func storedKey() throws -> SymmetricKey? {
        guard let stored = try keys.loadKey() else { return nil }
        guard stored.count == Self.keyLength else {
            throw VaultError.journalUnauthenticated(directory.path)
        }
        return SymmetricKey(data: stored)
    }
    /// Alle Journal-Dateien in fester Reihenfolge. Leer, wenn es den Ordner noch nicht gibt.
    func pendingFiles() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
