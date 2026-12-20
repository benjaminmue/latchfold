import Foundation
import LatchFoldCore

/// Schritte eines Vorgangs, in der Reihenfolge, in der sie gemeldet werden.
public enum VaultStep: String, Sendable, CaseIterable {
    /// Geprüft und im Journal vermerkt, sonst ist noch nichts geschehen.
    case prepared
    case imageCreated
    case imageAttached
    case contentCopied
    case contentVerified
    case imageDetached
    case headerWritten
    /// Die Kopie ist geprüft und vollständig. Ab hier wird fertiggestellt, nicht mehr verworfen.
    case committed
    /// Die Kopie steht am endgültigen Ort.
    case published
    /// Das Original ist gelöscht.
    case sourceRemoved

    public static let lockSequence = allCases
    public static let removeProtectionSequence: [VaultStep] = [
        .prepared, .imageAttached, .contentCopied, .contentVerified, .imageDetached,
        .committed, .published, .sourceRemoved,
    ]
}

public enum RecoveryOutcome: Equatable, Sendable {
    /// Der Vorgang war noch nicht geprüft. Die Kopie ist verworfen, das Original unverändert.
    case rolledBack
    /// Der Vorgang war geprüft und ist jetzt abgeschlossen.
    case completed
    /// Die Wiederherstellung ist gescheitert. Das Journal bleibt für den nächsten Versuch.
    case failed(String)
}

public struct RecoveryReport: Equatable, Sendable {
    public let journal: URL
    public let outcome: RecoveryOutcome

    public init(journal: URL, outcome: RecoveryOutcome) {
        self.journal = journal
        self.outcome = outcome
    }
}

/// Sperrt, entsperrt und entschützt Ordner.
///
/// Gesperrt ist ein Ordner ein Paket `Name.latchfold` mit Header und verschlüsseltem Image.
/// Entsperrt hängt das Image am ursprünglichen Ort des Ordners, das Paket ist ausgeblendet.
/// Die Aufrufe blockieren, bis sie fertig sind. Die App ruft sie ausserhalb des Hauptthreads.
public struct VaultEngine: Sendable {
    /// Meldet jeden abgeschlossenen Schritt. Wirft der Aufrufer, bricht der Vorgang ab: vor
    /// `committed` wird alles zurückgenommen, danach wird trotzdem fertiggestellt.
    public typealias ProgressHandler = (VaultStep) throws -> Void

    /// Das Ordner-Icon des Systems, als Vorgabe für das Icon des Volumes.
    public static let systemFolderIcon = URL(
        fileURLWithPath: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericFolderIcon.icns"
    )

    let images: any DiskImageTool
    let space: any VolumeSpaceProviding
    let journal: VaultJournal
    let folderIcon: URL?

    /// - Parameters:
    ///   - journalDirectory: Ordner für die Journale, siehe `StorageLocations.journal`.
    ///   - folderIcon: Icon für das Volume eines neu gesperrten Ordners. `nil` lässt es weg,
    ///     Finder zeigt den entsperrten Ordner dann als Laufwerk.
    public init(
        images: any DiskImageTool,
        journalDirectory: URL,
        space: any VolumeSpaceProviding = SystemVolumeSpace(),
        folderIcon: URL? = VaultEngine.systemFolderIcon
    ) {
        self.images = images
        self.space = space
        self.journal = VaultJournal(directory: journalDirectory)
        self.folderIcon = folderIcon
    }

    /// Stellt nach einem Absturz alle offenen Vorgänge fertig oder nimmt sie zurück.
    ///
    /// Nur beim Start aufrufen, bevor ein neuer Vorgang beginnt: ein gerade laufender Vorgang
    /// sähe für diese Funktion wie ein abgebrochener aus.
    public func recoverPendingOperations() throws -> [RecoveryReport] {
        try journal.pendingFiles().map { file in
            do {
                return RecoveryReport(journal: file, outcome: try recover(file))
            } catch {
                return RecoveryReport(journal: file, outcome: .failed(String(describing: error)))
            }
        }
    }

    /// Führt `body` aus. Scheitert es, wird der Vorgang über sein Journal aufgeräumt. War die
    /// Kopie schon geprüft, gilt der Vorgang danach als gelungen.
    func finishing(_ entry: JournalEntry, _ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            guard (try? recover(journal.file(for: entry))) == .completed else { throw error }
        }
    }

    func recover(_ file: URL) throws -> RecoveryOutcome {
        let entry = try journal.read(file)
        guard entry.isConsistent else {
            throw VaultError.journalInconsistent(file.path)
        }
        switch entry.phase {
        case .prepared:
            if MountTable.isMountpoint(entry.mountpointURL) {
                try images.detach(mountpoint: entry.mountpointURL)
            }
            try removeLeftoverDirectory(entry.mountpointURL)
            if FileManager.default.fileExists(atPath: entry.staging) {
                try FileManager.default.removeItem(at: entry.stagingURL)
            }
            try journal.remove(entry)
            return .rolledBack
        case .committed:
            try finalize(entry, progress: { _ in })
            return .completed
        }
    }

    /// Vermerkt die geprüfte Kopie im Journal und stellt fertig.
    func commit(_ entry: JournalEntry, progress: ProgressHandler) throws {
        var committed = entry
        committed.phase = .committed
        try journal.write(committed)
        try progress(.committed)
        try finalize(committed, progress: progress)
    }

    /// Bringt die Kopie an ihren Ort und löscht das Original. Jeder Teil lässt sich wiederholen,
    /// deshalb dient dieselbe Funktion dem normalen Ablauf und der Wiederherstellung.
    private func finalize(_ entry: JournalEntry, progress: ProgressHandler) throws {
        let files = FileManager.default
        if files.fileExists(atPath: entry.staging) {
            try files.moveItem(at: entry.stagingURL, to: entry.destinationURL)
        }
        guard files.fileExists(atPath: entry.destination) else {
            throw VaultError.journalInconsistent(journal.file(for: entry).path)
        }
        // Der Klartext verschwindet nur, wenn am Ziel ein Paket mit lesbarem Header liegt. Im
        // normalen Ablauf ist das immer so. Ein Journal dagegen ist eine Datei, die jeder
        // Prozess des Benutzers schreiben kann: eines, das auf einen fremden Ordner mit einem
        // leeren Nachbarn `Name.latchfold` zeigt, liesse LatchFold sonst diesen Ordner löschen.
        if entry.operation == .lock {
            let package = VaultPackage(directory: entry.destinationURL)
            guard package.isComplete, (try? package.readHeader()) != nil else {
                throw VaultError.journalInconsistent(journal.file(for: entry).path)
            }
        }
        try progress(.published)
        // Die Kopie soll auf der Disk liegen, bevor das Original verschwindet.
        sync()
        if files.fileExists(atPath: entry.source) {
            try files.removeItem(at: entry.sourceURL)
        }
        try progress(.sourceRemoved)
        try journal.remove(entry)
    }

    /// Kopiert den Inhalt von `source` nach `destination`, mit Metadaten.
    func copyContents(of source: URL, to destination: URL) throws {
        try images.runner.runChecked(
            Command(executable: SystemTool.ditto, arguments: [source.path, destination.path])
        )
    }

    /// Kopiert den Inhalt eines eingehängten Volumes nach `destination`, Eintrag für Eintrag.
    ///
    /// Was nur zum Volume gehört, wird weder gelesen noch kopiert: `.fseventsd`,
    /// `.Spotlight-V100` und `.Trashes` gehören root und lassen sich vom Benutzer nicht öffnen.
    /// Ein Lauf von `ditto` über die ganze Wurzel liest sie mit und kann daran scheitern. Ordner kopiert
    /// `ditto`, alles andere `FileManager`, weil `ditto` einem Link an oberster Stelle folgt.
    func copyVolumeContents(of mountpoint: URL, to destination: URL) throws {
        let files = FileManager.default
        for name in try files.contentsOfDirectory(atPath: mountpoint.path).sorted()
        where !VolumeRoot.systemNames.contains(name) {
            let source = mountpoint.appendingPathComponent(name)
            let target = destination.appendingPathComponent(name)
            if try files.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeDirectory {
                try copyContents(of: source, to: target)
            } else {
                try files.copyItem(at: source, to: target)
            }
        }
    }

    /// Vergleicht Dateizahl, Grössen und SHA-256 jeder Datei. Was nur zum Volume gehört,
    /// zählt nicht mit.
    func verify(copy: URL, against original: URL) throws {
        let expected = try TreeManifest.scan(original, hashing: true, ignoring: VolumeRoot.systemNames)
        let actual = try TreeManifest.scan(copy, hashing: true, ignoring: VolumeRoot.systemNames)
        if let path = expected.firstDifference(from: actual) {
            throw VaultError.verificationFailed(relativePath: path)
        }
    }

    /// Hängt ein nur für den Vorgang eingehängtes Image wieder aus und entfernt seinen Ordner.
    func detachTemporaryMount(at mountpoint: URL) throws {
        try images.detach(mountpoint: mountpoint)
        try removeLeftoverDirectory(mountpoint)
    }

    /// Entfernt einen leeren Ordner, der vom Einhängen übrig ist. Fehlt er, geschieht nichts.
    ///
    /// Gelöscht wird nie rekursiv. Liegt etwas anderes als Finders `.DS_Store` darin, gehört es
    /// nicht LatchFold und bleibt stehen.
    func removeLeftoverDirectory(_ directory: URL) throws {
        let files = FileManager.default
        guard let type = try? files.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType else {
            return
        }
        guard type == .typeDirectory, !MountTable.isMountpoint(directory),
              try files.contentsOfDirectory(atPath: directory.path).allSatisfy({ $0 == ".DS_Store" })
        else {
            throw VaultError.mountpointOccupied(directory.path)
        }
        try? files.removeItem(at: directory.appendingPathComponent(".DS_Store"))
        guard rmdir(directory.path) == 0 else {
            throw VaultError.mountpointOccupied(directory.path)
        }
    }
}
