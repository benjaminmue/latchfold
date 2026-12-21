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
    /// Dasselbe gilt für ein geprüftes Sperren, dessen Original sich seither geändert hat.
    case rolledBack
    /// Der Vorgang war geprüft und ist jetzt abgeschlossen.
    case completed
    /// Ein Sperren endete, als das Löschen des Originals schon begonnen haben konnte, und das
    /// Original wurde seither verändert. Gelöscht wurde nichts: die gesperrte Kopie ist
    /// vollständig, das Original liegt am genannten, versteckten Pfad, das Journal bleibt.
    /// Ist das Original von dort weg, schliesst der nächste Start den Vorgang ab.
    case originalChanged(String)
    /// Ein Sperren ist fertig, aber vom Original des Ordners `folder` liess sich ein Teil nicht
    /// löschen. Die gesperrte Kopie ist vollständig, der Rest liegt am versteckten Pfad
    /// `remainder`, das Journal bleibt. Jeder Start versucht das Löschen erneut. Ist der Rest
    /// von dort weg, schliesst der nächste Start den Vorgang ab.
    case originalRemains(folder: String, remainder: String)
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
    let openFiles: @Sendable (URL) -> OpenFilesReport

    /// - Parameters:
    ///   - journalDirectory: Ordner für die Journale, siehe `StorageLocations.journal`.
    ///   - journalKeys: Ablage des Schlüssels, der die Journale authentifiziert. Produktiv ein
    ///     `HardwareConfigurationKeyStore` mit dem Zweck `journal`.
    ///   - folderIcon: Icon für das Volume eines neu gesperrten Ordners. `nil` lässt es weg,
    ///     Finder zeigt den entsperrten Ordner dann als Laufwerk.
    ///   - openFiles: Welche Programme unter einem Ordner etwas zum Schreiben offen halten
    ///     oder darin stehen. Gefragt wird vor dem Sperren und noch einmal unmittelbar vor dem
    ///     Löschen des Originals. Wer nur liest, zählt nicht: was sich ändert, zeigt der
    ///     Vergleich mit dem Zustand vor dem Kopieren.
    public init(
        images: any DiskImageTool,
        journalDirectory: URL,
        journalKeys: any ConfigurationKeyStore,
        space: any VolumeSpaceProviding = SystemVolumeSpace(),
        folderIcon: URL? = VaultEngine.systemFolderIcon,
        openFiles: @escaping @Sendable (URL) -> OpenFilesReport = OpenFileScanner.scanWriters(below:)
    ) {
        self.images = images
        self.space = space
        self.journal = VaultJournal(directory: journalDirectory, keys: journalKeys)
        self.folderIcon = folderIcon
        self.openFiles = openFiles
    }

    /// Stellt nach einem Absturz alle offenen Vorgänge fertig oder nimmt sie zurück.
    ///
    /// Nur beim Start aufrufen, bevor ein neuer Vorgang beginnt: ein gerade laufender Vorgang
    /// sähe für diese Funktion wie ein abgebrochener aus.
    ///
    /// Ein Journal ohne gültigen Prüfwert, mit Pfaden, die LatchFold nicht so gewählt hätte,
    /// oder zu Ordnern, die nicht die Marke seines Vorgangs tragen, wird als gescheitert
    /// gemeldet und bleibt liegen. Gelöscht wird dann nichts. Dasselbe gilt für ein Sperren,
    /// dessen Original verändert wurde, nachdem sein Löschen begonnen haben kann. Liess sich
    /// das Original eines fertigen Sperrens nicht ganz löschen, meldet jeder Start das als
    /// `originalRemains`, bis der Rest weg ist.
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
            try discardCopy(of: entry)
            try journal.remove(entry)
            return .rolledBack
        case .committed, .discarding:
            do {
                try finalize(entry, progress: { _ in })
                return .completed
            } catch VaultError.sourceChanged, VaultError.sourceInUse {
                return .rolledBack
            } catch VaultError.originalChanged(let original) {
                return .originalChanged(original)
            } catch VaultError.originalRemains(let folder, let remainder) {
                return .originalRemains(folder: folder, remainder: remainder)
            }
        }
    }

    /// Legt den Ordner an, in dem die Kopie entsteht, und markiert ihn als den dieses Vorgangs.
    /// Bricht der Vorgang dazwischen ab, bleibt ein leerer Ordner, den `discardCopy` entfernt.
    ///
    /// Der Ordner ist nur für den Besitzer offen, siehe `PrivateDirectory`: beim Entschützen
    /// liegt der Klartext darin, beim Sperren hängt das Volume mit dem Klartext darunter.
    func createStaging(for entry: JournalEntry) throws {
        try PrivateDirectory.create(at: entry.stagingURL)
        try OperationMarker.set(entry.marker, on: entry.stagingURL)
    }

    /// Verwirft die ungeprüfte Kopie. Rekursiv gelöscht wird nur ein Ordner mit der Marke
    /// dieses Vorgangs. Liegt am Pfad der Kopie etwas anderes, bleibt es stehen und der Vorgang
    /// scheitert, ausser es ist ein leerer Ordner.
    private func discardCopy(of entry: JournalEntry) throws {
        let owned = OperationMarker.isSet(entry.marker, on: entry.stagingURL)
        // Beim Sperren hängt das Image im Ordner der Kopie, beim Entschützen im Paket.
        if owned || entry.operation == .removeProtection {
            if MountTable.isMountpoint(entry.mountpointURL) {
                try images.detach(mountpoint: entry.mountpointURL)
            }
            try removeLeftoverDirectory(entry.mountpointURL)
        }
        if owned {
            try FileManager.default.removeItem(at: entry.stagingURL)
        } else {
            try removeLeftoverDirectory(entry.stagingURL)
        }
    }

    /// Vermerkt die geprüfte Kopie im Journal und stellt fertig.
    ///
    /// - Parameter sourceFingerprint: Beim Sperren der Zustand des Originals vor dem Kopieren.
    func commit(_ entry: JournalEntry, sourceFingerprint: TreeFingerprint? = nil, progress: ProgressHandler) throws {
        var committed = entry
        committed.phase = .committed
        if let sourceFingerprint {
            try journal.storeFingerprint(sourceFingerprint, for: entry)
            committed.sourceFingerprint = sourceFingerprint.digest
        }
        try journal.write(committed)
        try progress(.committed)
        try finalize(committed, progress: progress)
    }

    /// Bringt die Kopie an ihren Ort und löscht das Original. Jeder Teil lässt sich wiederholen,
    /// deshalb dient dieselbe Funktion dem normalen Ablauf und der Wiederherstellung.
    ///
    /// Beim Sperren wirft sie, wenn das Original nicht mehr aussieht wie vor dem Kopieren oder
    /// ein Programm darin schreibt, siehe `requireRecordedOriginal`.
    private func finalize(_ entry: JournalEntry, progress: ProgressHandler) throws {
        var entry = entry
        // Bis zum Vermerk `discarding` ist vom Original sicher noch nichts gelöscht.
        let untouched = entry.phase == .committed
        if untouched {
            try publish(entry)
            try progress(.published)
            // Die Kopie soll auf der Disk liegen, bevor das Original verschwindet.
            sync()
            if entry.operation == .lock {
                try retireSource(of: entry)
            }
            // Der Vermerk steht vor der letzten Prüfung, damit zwischen ihr und dem Löschen
            // nichts mehr geschrieben wird. Nach einem Absturz heisst er: ein Teil des
            // Originals kann schon fehlen, das allein ist keine Änderung.
            entry.phase = .discarding
            try journal.write(entry)
        }
        if FileManager.default.fileExists(atPath: entry.doomedURL.path) {
            try requirePublishedCopy(of: entry)
            if entry.operation == .lock {
                try requireRecordedOriginal(of: entry, untouched: untouched)
                // Unmittelbar nach der Prüfung, ohne einen Schritt dazwischen.
                try removeOriginal(of: entry)
            } else {
                try FileManager.default.removeItem(at: entry.doomedURL)
            }
        }
        try progress(.sourceRemoved)
        OperationMarker.clear(from: entry.destinationURL)
        // Zuletzt, weil Rechte und Zugriffsliste auch LatchFold am Schreiben hindern können.
        // Fehlt der Ordner bei einem zweiten Anlauf, gibt es nichts mehr zu setzen.
        if let access = entry.restoredAccess, isPlainFolder(entry.destinationURL) {
            try access.apply(to: entry.destinationURL)
        }
        try journal.remove(entry)
    }

    /// Löscht das zur Seite gerückte Original eines gesperrten Ordners.
    ///
    /// Vor dem Sperren hat `RemovalCheck` geprüft, dass sich alles löschen lässt. Scheitert
    /// es trotzdem, etwa weil sich seither der Ordner darüber geändert hat, wirft der Vorgang
    /// `originalRemains`: das Paket ist vollständig und bleibt, der Rest des Originals bleibt
    /// am versteckten Namen, das Journal auch. Der nächste Start prüft den Rest wie jedes
    /// unterbrochene Löschen und versucht es erneut. Hat der Benutzer ihn inzwischen entfernt,
    /// gibt es nichts mehr zu löschen und der Vorgang ist abgeschlossen.
    private func removeOriginal(of entry: JournalEntry) throws {
        // Schon Teil des Löschens: ein Original mit Rechten 0555 liesse sich nicht leeren.
        RootAttributes.liftRestrictions(from: entry.doomedURL)
        do {
            try FileManager.default.removeItem(at: entry.doomedURL)
        } catch {
            throw VaultError.originalRemains(folder: entry.source, remainder: entry.doomedURL.path)
        }
    }

    /// Benennt die Kopie an ihren endgültigen Ort um und prüft, dass sie dort liegt. Sie
    /// bekommt den Namen in der Schreibweise des Originals, siehe `ExactName`.
    private func publish(_ entry: JournalEntry) throws {
        let files = FileManager.default
        if files.fileExists(atPath: entry.staging) {
            guard OperationMarker.isSet(entry.marker, on: entry.stagingURL) else {
                throw VaultError.journalInconsistent(journal.file(for: entry).path)
            }
            try files.moveItem(at: entry.stagingURL, to: entry.destinationURL)
        }
        try requirePublishedCopy(of: entry)
        ExactName.apply(entry.destinationName, to: entry.destinationURL)
    }

    /// Das Original verschwindet nur, wenn am Ziel die Kopie dieses Vorgangs liegt: der Ordner
    /// mit seiner Marke, beim Sperren ausserdem ein Paket mit lesbarem Header. Ein Journal, das
    /// auf einen fremden Ordner mit einem Nachbarn passenden Namens zeigt, oder auf ein Paket,
    /// neben dem bloss ein leerer Ordner liegt, liesse LatchFold sonst Daten löschen, deren
    /// Kopie es nie angelegt hat.
    private func requirePublishedCopy(of entry: JournalEntry) throws {
        var holdsCopy = OperationMarker.isSet(entry.marker, on: entry.destinationURL)
        if holdsCopy, entry.operation == .lock {
            let package = VaultPackage(directory: entry.destinationURL)
            holdsCopy = package.isComplete && (try? package.readHeader()) != nil
        }
        guard holdsCopy else {
            throw VaultError.journalInconsistent(journal.file(for: entry).path)
        }
    }

    /// Rückt das Original beim Sperren an einen versteckten Namen, bevor es geprüft und
    /// gelöscht wird: wer danach über den alten Pfad schreibt, bekommt einen Fehler, statt in
    /// einen Ordner zu schreiben, der gleich verschwindet.
    ///
    /// Liegt am Ort des Originals kein gewöhnlicher Ordner mehr, gibt es nichts zu löschen und
    /// nichts zu vergleichen. Das Paket ist dann die einzige Kopie und bleibt.
    private func retireSource(of entry: JournalEntry) throws {
        let retired = entry.retiredSourceURL
        guard !FileManager.default.fileExists(atPath: retired.path), isPlainFolder(entry.sourceURL) else { return }
        try FileManager.default.moveItem(at: entry.sourceURL, to: retired)
    }

    /// Die eine Prüfung, nach der der Klartext gelöscht wird, im normalen Ablauf wie bei der
    /// Wiederherstellung. Gelöscht wird nur, wenn
    /// - am versteckten Namen derselbe Ordner liegt wie vor dem Kopieren (Volume und
    ///   Dateinummer), kein Link und kein anderer Ordner,
    /// - jeder Eintrag darin genau so im vermerkten Zustand steht, siehe `TreeFingerprint`,
    /// - und kein Programm darin etwas zum Schreiben offen hält, denn ein offener Deskriptor
    ///   schreibt auch nach dem Umbenennen weiter. Wer nur liest, hält nichts auf.
    ///
    /// `untouched` heisst: dieser Lauf hat noch nichts gelöscht, es darf also auch nichts
    /// fehlen. Stimmt dann etwas nicht, kehrt der Ordner an seinen Ort zurück, das Paket
    /// verschwindet, und der Vorgang wirft `sourceChanged` oder `sourceInUse`.
    ///
    /// Sonst war das Löschen schon im Gang, als die App endete. Fehlen darf dann etwas, aber
    /// was noch da ist, muss vermerkt sein. Stimmt das nicht, wirft der Vorgang
    /// `originalChanged`: nichts wird gelöscht, Paket, Original und Journal bleiben. Zurück an
    /// seinen Ort kann das Original dann nicht mehr, es ist womöglich nicht mehr vollständig.
    ///
    /// Was bleibt: zwischen dieser Prüfung und dem Löschen liegen Millisekunden. Ein Programm,
    /// das genau dann über den versteckten Namen eine Datei öffnet oder in eine eingeblendete
    /// Datei schreibt, verliert, was es schreibt. Einen Ordnerbaum kann ein Programm ohne
    /// Sonderrechte nicht für andere sperren.
    private func requireRecordedOriginal(of entry: JournalEntry, untouched: Bool) throws {
        let retired = entry.retiredSourceURL
        let recorded = try journal.fingerprint(of: entry)
        let holders = openFiles(retired).processNames
        let present = try? TreeFingerprint.scan(retired)
        let asRecorded = present.map { untouched ? $0 == recorded : recorded.covers($0) } ?? false
        if asRecorded, holders.isEmpty { return }
        guard untouched else {
            throw VaultError.originalChanged(retired.path)
        }

        // Zurück auf `committed`: endet die App mitten im Zurücknehmen, prüft der nächste Start
        // wieder streng. Liegt am alten Ort inzwischen etwas anderes, scheitert das
        // Umbenennen. Dann bleibt alles stehen, auch das Journal.
        var reopened = entry
        reopened.phase = .committed
        try journal.write(reopened)
        try FileManager.default.moveItem(at: retired, to: entry.sourceURL)
        ExactName.apply(entry.folderName, to: entry.sourceURL)
        try FileManager.default.removeItem(at: entry.destinationURL)
        try journal.remove(entry)
        throw asRecorded ? VaultError.sourceInUse(processNames: holders) : VaultError.sourceChanged
    }

    /// Ein gewöhnlicher Ordner: kein symbolischer Link und kein eingehängtes Volume, also auch
    /// kein gerade entsperrter Ordner.
    func isPlainFolder(_ folder: URL) -> Bool {
        let type = try? FileManager.default.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType
        return type == .typeDirectory && !MountTable.isMountpoint(folder)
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
    ///
    /// Beide Wege legen den Eintrag an oberster Stelle mit zerlegten Umlauten an. Er bekommt
    /// danach die Schreibweise zurück, die er im Volume hat, siehe `ExactName`. Darunter
    /// kopiert `ditto` die Namen unverändert.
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
            ExactName.apply(name, to: target)
        }
    }

    /// Vergleicht Dateizahl, Grössen und SHA-256 jeder Datei. Was nur zum Volume gehört,
    /// zählt nicht mit, Finders `.DS_Store` auch nicht: schreibt Finder sie zwischen Kopieren
    /// und Vergleich neu, ist die Kopie deshalb nicht falsch.
    func verify(copy: URL, against original: URL) throws {
        let expected = try TreeManifest.scan(original, hashing: true, ignoring: VolumeRoot.systemNames)
        let actual = try TreeManifest.scan(copy, hashing: true, ignoring: VolumeRoot.systemNames)
        if let path = expected.withoutViewMetadata.firstDifference(from: actual.withoutViewMetadata) {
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
