import Foundation
import LatchFoldCore

public enum VaultError: Error, Equatable, Sendable {
    /// Kein gewöhnlicher Ordner: fehlt, ist eine Datei, ein symbolischer Link oder ein Volume.
    case notAFolder(String)
    /// Kein Paket von LatchFold: falsche Endung, oder Header oder Image fehlen.
    case notAPackage(String)
    /// Am Zielpfad liegt schon etwas.
    case destinationExists(String)
    case insufficientSpace(requiredBytes: Int64, availableBytes: Int64)
    /// Die Kopie weicht vom Original ab. Das Original bleibt unangetastet.
    case verificationFailed(relativePath: String)
    case alreadyUnlocked
    /// Direkt im Ordner liegt ein Eintrag mit einem Namen, den macOS auf jedem Volume selbst
    /// verwendet, zum Beispiel `.Trashes`. Im Image wäre er vom System nicht zu unterscheiden.
    case reservedName(String)
    /// Im Ordner liegt etwas, das sich nicht kopieren lässt: eine FIFO, ein Socket oder eine
    /// Gerätedatei. Genannt wird der erste solche Eintrag, relativ zum Ordner.
    case specialFile(relativePath: String)
    /// Das Volume im Image ist nicht mehr das, das beim Sperren angelegt wurde: es wurde
    /// gelöscht oder neu formatiert. Was gesperrt war, ist nicht mehr darin.
    case volumeReplaced
    /// Am Ort des Ordners liegt etwas, das nicht LatchFold gehört.
    case mountpointOccupied(String)
    /// Ein Journal verweist auf Pfade, die nicht zu einem Vorgang von LatchFold passen.
    case journalInconsistent(String)
    /// Ein Journal trägt keinen gültigen Prüfwert: es stammt nicht von LatchFold auf diesem Mac,
    /// wurde verändert, oder sein Schlüssel fehlt. Die Wiederherstellung rührt dann nichts an.
    case journalUnauthenticated(String)
    /// Der Ordner hat sich geändert, während er gesperrt wurde. Er bleibt, wie er jetzt ist,
    /// und es gibt kein Paket.
    case sourceChanged
    /// Ein Programm hält etwas im Ordner offen, der gesperrt werden soll. Genannt werden die
    /// Programme. Der Ordner bleibt, wie er ist, und es gibt kein Paket.
    case sourceInUse(processNames: [String])
    /// Nur bei der Wiederherstellung: das zur Seite gerückte Original eines gesperrten Ordners
    /// sieht nicht mehr aus wie vor dem Kopieren, während sein Löschen schon begonnen haben
    /// kann. Gelöscht wurde nichts, die gesperrte Kopie ist vollständig, das Journal bleibt.
    /// Genannt wird der Pfad des Originals.
    case originalChanged(String)
    /// Der Ordner oder etwas darin liesse sich nach dem Sperren nicht löschen, der Klartext
    /// bliebe neben dem Paket stehen. Gesperrt wird dann nicht, und es ist nichts verändert.
    /// Genannt wird der erste solche Eintrag relativ zum Ordner, `.` für den Ordner selbst.
    case cannotRemoveOriginal(relativePath: String, reason: RemovalObstacle)
    /// Das Paket ist vollständig, aber das Original liess sich nicht ganz löschen, obwohl
    /// die Prüfung vor dem Sperren nichts fand. Was übrig ist, liegt unter `remainder`, einem
    /// versteckten Nachbarn des Pakets. Das Journal bleibt, bis der Rest weg ist.
    case originalRemains(folder: String, remainder: String)
}

/// Das Paket eines geschützten Ordners: `Name.latchfold` mit `header.json` und `data.sparsebundle`.
public struct VaultPackage: Equatable, Sendable {
    public static let pathExtension = "latchfold"
    static let headerFileName = "header.json"
    static let imageFileName = "data.sparsebundle"
    /// Obergrenze für `header.json`. Ein Header mit Passwort-Slot, acht Codes und Touch ID
    /// hat rund drei Kilobyte.
    static let maximumHeaderBytes = 256 << 10

    public let url: URL

    /// Für ein vorhandenes Paket. Geprüft wird nur die Endung.
    public init(url: URL) throws {
        guard url.pathExtension == Self.pathExtension else {
            throw VaultError.notAPackage(url.path)
        }
        self.init(directory: url)
    }

    /// Das Paket, das zu einem Ordner gehört: gleicher Ort, Name plus Endung.
    public init(protecting folder: URL) {
        self.init(directory: folder.appendingPathExtension(Self.pathExtension))
    }

    /// Für den Ordner, in dem ein Paket erst entsteht. Er trägt die Endung noch nicht.
    /// Der Pfad steht in der einen Schreibweise, in der auch das Register ihn führt.
    init(directory: URL) {
        url = FolderPath.canonical(directory)
    }

    /// Name des Ordners, wie der Benutzer ihn kennt.
    public var displayName: String {
        folder.lastPathComponent
    }

    /// Name des Ordners in der Schreibweise, in der das Paket auf der Disk steht, siehe
    /// `ExactName`. Das Paket trägt sie vom Original weiter, auch wenn es umbenannt wird.
    var exactFolderName: String {
        (ExactName.onDisk(url) as NSString).deletingPathExtension
    }

    /// Ort des Ordners. Entsperrt hängt hier das Volume.
    public var folder: URL {
        url.deletingPathExtension()
    }

    var header: URL {
        url.appendingPathComponent(Self.headerFileName)
    }

    private var headerStore: FileBlobStore {
        FileBlobStore(url: header, maximumBytes: Self.maximumHeaderBytes)
    }

    var image: URL {
        url.appendingPathComponent(Self.imageFileName, isDirectory: true)
    }

    /// Ob Header und Image vorhanden sind.
    var isComplete: Bool {
        let files = FileManager.default
        return files.fileExists(atPath: header.path) && files.fileExists(atPath: image.path)
    }

    /// Liest den Header. Er ist nicht vertrauenswürdig: ein Paket kann von überall her
    /// stammen. Gelesen wird nur eine gewöhnliche Datei bis `maximumHeaderBytes`, alles
    /// andere ist kein Paket von LatchFold.
    public func readHeader() throws -> VaultHeader {
        do {
            guard let data = try headerStore.loadBlob() else {
                throw VaultError.notAPackage(url.path)
            }
            return try VaultHeader.decode(data)
        } catch is BlobStoreError {
            throw VaultError.notAPackage(url.path)
        }
    }

    /// Ersetzt den Header als Ganzes. Ein ungültiger Header wird nicht geschrieben.
    public func writeHeader(_ header: VaultHeader) throws {
        try header.validate()
        try headerStore.storeBlob(header.encoded())
    }

    /// Liest den Header, wendet `change` an und speichert das Ergebnis. Der Weg für
    /// Passwortwechsel, neue Wiederherstellungscodes, verbrauchte Codes und Touch ID.
    /// Wirft `change`, bleibt die Datei unverändert.
    public func updateHeader<Value>(_ change: (inout VaultHeader) throws -> Value) throws -> Value {
        var header = try readHeader()
        let value = try change(&header)
        try writeHeader(header)
        return value
    }
}
