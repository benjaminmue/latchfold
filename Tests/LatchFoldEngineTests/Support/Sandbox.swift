import Foundation
import LatchFoldCore
import LatchFoldTestSupport
import Testing
@testable import LatchFoldEngine

/// Eigener Ordner je Test unter dem temporären Verzeichnis. Nie in Dokumenten oder Schreibtisch.
struct Sandbox {
    static let namePrefix = "latchfold-engine-tests-"

    let root: URL
    /// Schlüssel der Journale. Alle Engines eines Tests teilen ihn, wie Läufe derselben App.
    let journalKeys = InMemoryStore()

    init() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.namePrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // In der Schreibweise des Kernels (`/private/var`), in der auch Pakete ihren Pfad führen.
        root = URL(fileURLWithPath: FolderPath.resolved(directory), isDirectory: true)
    }

    var journalDirectory: URL {
        root.appendingPathComponent("journal", isDirectory: true)
    }

    func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    var journal: VaultJournal {
        VaultJournal(directory: journalDirectory, keys: journalKeys)
    }

    func engine(
        images: any DiskImageTool = DiskImageTools.preferred(),
        space: any VolumeSpaceProviding = SystemVolumeSpace(),
        openFiles: @escaping @Sendable (URL) -> OpenFilesReport = OpenFileScanner.scanWriters(below:)
    ) -> VaultEngine {
        VaultEngine(
            images: images, journalDirectory: journalDirectory, journalKeys: journalKeys,
            space: space, openFiles: openFiles
        )
    }

    /// Journal eines Sperrens ab "geprüft", mit dem Zustand von `original` daneben abgelegt,
    /// wie `VaultEngine.commit` es schreibt. Das Journal selbst schreibt der Aufrufer.
    func verifiedLock(
        of package: VaultPackage, phase: JournalEntry.Phase = .committed, original: URL
    ) throws -> JournalEntry {
        let fingerprint = try TreeFingerprint.scan(original)
        let entry = JournalEntry(operation: .lock, package: package, phase: phase, sourceFingerprint: fingerprint.digest)
        try journal.storeFingerprint(fingerprint, for: entry)
        return entry
    }

    /// Ordner mit Inhalt, der die heiklen Fälle abdeckt: Unterordner, leerer Ordner, Umlaute,
    /// versteckte Datei, symbolischer Link, Rechte und erweiterte Attribute.
    @discardableResult
    func makeFolder(_ name: String = "Tax 2026") throws -> URL {
        let files = FileManager.default
        let folder = url(name)
        try files.createDirectory(at: folder.appendingPathComponent("sub/deep"), withIntermediateDirectories: true)
        try files.createDirectory(at: folder.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try Data("alpha \(Self.marker)\n".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data((0 ..< 200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            .write(to: folder.appendingPathComponent("sub/b.bin"))
        try Data("deep".utf8).write(to: folder.appendingPathComponent("sub/deep/c.txt"))
        try Data("umlaut".utf8).write(to: folder.appendingPathComponent("\u{00DC}ber uns.txt"))
        try Data("hidden".utf8).write(to: folder.appendingPathComponent(".hidden"))
        try Data().write(to: folder.appendingPathComponent("leer.txt"))
        try files.createSymbolicLink(atPath: folder.appendingPathComponent("link").path, withDestinationPath: "a.txt")
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.appendingPathComponent("a.txt").path)
        let value = Array("wert".utf8)
        #expect(setxattr(folder.appendingPathComponent("a.txt").path, "ch.bebamu.test", value, value.count, 0, 0) == 0)
        // Je ein Ordner und eine Datei mit Zugriffsliste, damit sie sich ändern und entfernen lässt.
        try AccessList.add(AccessList.read, to: folder.appendingPathComponent("sub/deep"))
        try AccessList.add(AccessList.read, to: folder.appendingPathComponent("leer.txt"))
        return folder
    }

    /// Ordner, dessen Namen mit den Aufrufen des Systems angelegt sind und deshalb genau die
    /// verlangten Bytes tragen. `FileManager` und `URL` würden jeden Umlaut zerlegen.
    ///
    /// An oberster Stelle und darunter steht je ein Ordner und eine Datei in zusammengesetzter
    /// (`composed`) und in zerlegter Schreibweise (`decomposed`), dazu ein Link.
    @discardableResult
    func makeFolderWithExactNames(_ name: String) throws -> URL {
        let folder = root.path + "/" + name
        let directories = ["", "/Vertr\u{00E4}ge", "/Pla\u{0308}ne", "/Vertr\u{00E4}ge/Entw\u{00FC}rfe", "/Pla\u{0308}ne/Ru\u{0308}ckbau"]
        for directory in directories {
            #expect(mkdir(folder + directory, 0o755) == 0, "\(directory)")
        }
        let files = [
            "/\u{00FC}bersicht.html", "/U\u{0308}bersicht alt.html", "/Vertr\u{00E4}ge/Geb\u{00FC}hren.txt",
            "/Vertr\u{00E4}ge/Lo\u{0308}hne.txt", "/Pla\u{0308}ne/Gr\u{00F6}ssen.txt", "/Pla\u{0308}ne/Ru\u{0308}ckbau/Ma\u{0308}ngel.txt",
        ]
        for file in files {
            let descriptor = open(folder + file, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            #expect(descriptor >= 0 && write(descriptor, file, file.utf8.count) == file.utf8.count, "\(file)")
            close(descriptor)
        }
        #expect(symlink("\u{00FC}bersicht.html", folder + "/Verkn\u{00FC}pfung") == 0)
        try AccessList.add(AccessList.read, to: URL(fileURLWithPath: folder + "/Vertr\u{00E4}ge"))
        return url(name)
    }

    /// Text, der im Klartext vorkommt und im Paket nicht auffindbar sein darf.
    static let marker = "LATCHFOLD-PLAINTEXT-MARKER"

    /// Hängt alles aus, was unter dem Ordner noch eingehängt ist, und löscht ihn.
    func cleanUp() {
        let runner = ProcessCommandRunner()
        let mounted = (try? runner.run(Command(executable: "/sbin/mount", arguments: [])))?.output ?? ""
        for line in mounted.split(separator: "\n") {
            guard let start = line.range(of: " on \(FolderPath.resolved(root))/"), let end = line.range(of: " (", options: .backwards)
            else { continue }
            let mountpoint = String(line[line.index(start.lowerBound, offsetBy: 4) ..< end.lowerBound])
            _ = try? runner.run(Command(executable: "/usr/bin/hdiutil", arguments: ["detach", mountpoint, "-force"]))
        }
        // Ein gelöschtes Volume hängt das System unter /Volumes neu ein. Gefunden wird es über
        // sein Image, das in diesem Ordner liegt.
        let listing = (try? runner.run(Command(executable: "/usr/bin/hdiutil", arguments: ["info", "-plist"])))?.output ?? ""
        for image in AttachedImages(listing: listing).images where image.path.contains(root.lastPathComponent) {
            _ = try? runner.run(Command(executable: "/usr/bin/hdiutil", arguments: ["detach", image.device, "-force"]))
        }
        // Tests legen geschützte und unlesbare Einträge an. Mit Flags, ohne Rechte oder mit
        // einer Zugriffsliste liessen sie sich nicht löschen. Die Flags zuerst: mit ihnen
        // ändert sich nichts. Die Listen fallen im eigenen Prozess weg, über den Pfad:
        // `chmod -R -N` öffnet jeden Eintrag und bliebe an einer FIFO hängen.
        for (tool, arguments) in [("/usr/bin/chflags", ["-R", "-P", "nouchg,nouappnd"]), ("/bin/chmod", ["-R", "u+rwX"])] {
            _ = try? runner.run(Command(executable: tool, arguments: arguments + [root.path]))
        }
        for path in [""] + ((try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? []) {
            try? AccessControlList.write(nil, at: root.path + "/" + path)
        }
        try? FileManager.default.removeItem(at: root)
    }
}

/// Systemordner, wie ein eingehängtes Volume sie dem Benutzer zeigt: vorhanden, mit Inhalt,
/// aber nicht lesbar. Auf einem echten Volume gehören sie root, hier genügt `chmod 000`.
enum UnreadableSystemItems {
    static let names = [".fseventsd", ".Spotlight-V100"]

    static func plant(in root: URL) throws {
        let files = FileManager.default
        for name in names {
            let directory = root.appendingPathComponent(name, isDirectory: true)
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("system".utf8).write(to: directory.appendingPathComponent("0000000000000001"))
            try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: directory.path)
            // Die Voraussetzung der Tests: der Ordner lässt sich wirklich nicht auflisten.
            #expect(throws: (any Error).self) { try files.contentsOfDirectory(atPath: directory.path) }
        }
    }
}

/// Zugriffslisten (ACL) für Tests, gesetzt mit `chmod` wie von einem Benutzer im Terminal.
enum AccessList {
    /// Erlaubt, was die Rechte ohnehin erlauben: keine Regel hier hindert einen Vorgang.
    static let read = "everyone allow read"
    static let readAttributes = "everyone allow readattr"

    static func add(_ rule: String, to url: URL) throws {
        try ProcessCommandRunner().runChecked(Command(executable: "/bin/chmod", arguments: ["+a", rule, url.path]))
    }

    static func remove(from url: URL) throws {
        try ProcessCommandRunner().runChecked(Command(executable: "/bin/chmod", arguments: ["-N", url.path]))
    }

    /// Die Liste als Text, `nil` ohne Liste.
    static func text(of url: URL) -> String? {
        guard let list = acl_get_link_np(url.path, ACL_TYPE_EXTENDED) else { return nil }
        defer { acl_free(UnsafeMutableRawPointer(list)) }
        guard let text = acl_to_text(list, nil) else { return nil }
        defer { acl_free(text) }
        return String(cString: text)
    }
}

/// Namen als Bytes in Hex, damit ein Vergleich die Schreibweise der Umlaute sieht. Swift
/// vergleicht Strings nach ihrer Bedeutung und hielte beide Schreibweisen für gleich.
func exactNames(below directory: URL) throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: directory.path)
        .filter { path in !VolumeRoot.systemNames.contains { path == $0 || path.hasPrefix($0 + "/") } }
        .map(hex).sorted()
}

/// Dasselbe für die Einträge direkt in `directory`.
func exactNames(in directory: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).map(hex).sorted()
}

func hex(_ name: String) -> String {
    name.utf8.map { String(format: "%02x", $0) }.joined()
}

/// Führt `body` in einem frischen Ordner aus und räumt danach in jedem Fall auf.
func withSandbox(_ body: (Sandbox) throws -> Void) throws {
    let sandbox = try Sandbox()
    defer { sandbox.cleanUp() }
    try body(sandbox)
}

/// Inhalt eines Ordners für den Vergleich vor und nach einem Vorgang.
func contents(of folder: URL) throws -> TreeManifest {
    try TreeManifest.scan(folder, hashing: true, ignoring: VolumeRoot.systemNames)
}

func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
}

func isHidden(_ url: URL) throws -> Bool {
    try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isHiddenKey]).isHidden == true
}

/// Header und Schlüssel für Tests. PBKDF2, weil dieses Modul Argon2id nicht kennt. Ohne
/// Wiederherstellungscodes, damit das Anlegen nur eine Ableitung kostet.
enum TestVault {
    static let password = "correct horse battery"
    static let kdf = PBKDF2KeyDerivation()

    static func make() throws -> NewVault {
        var generator = SystemRandomNumberGenerator()
        return try VaultHeader.create(
            password: password, parameters: .pbkdf2Default, kdf: kdf, recoveryCodeCount: 0, using: &generator
        )
    }

    /// Einmal abgeleitet und von allen Tests benutzt, die nur irgendeinen gültigen Header brauchen.
    static let shared = Result { try make() }
}

extension VaultHeader {
    /// Der Header, wie er vor dem Sperren war: ohne die Kennung des Volumes.
    var forgettingVolume: VaultHeader {
        var copy = self
        copy.volumeID = nil
        return copy
    }
}

struct Interrupted: Error, Equatable {
    let step: VaultStep
}

/// Meldet Schritte mit und wirft beim gewünschten Schritt, wie ein Absturz genau dort.
final class StepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [VaultStep] = []
    private let failingStep: VaultStep?

    init(failingAt step: VaultStep? = nil) {
        failingStep = step
    }

    var steps: [VaultStep] { lock.withLock { recorded } }

    func handle(_ step: VaultStep) throws {
        lock.withLock { recorded.append(step) }
        if step == failingStep { throw Interrupted(step: step) }
    }
}

/// Zeichnet Aufrufe auf und antwortet nach Drehbuch, ohne ein Werkzeug zu starten.
final class ScriptedRunner: CommandRunning, @unchecked Sendable {
    struct Unavailable: Error, Equatable {}

    private let lock = NSLock()
    private var recorded: [Command] = []
    private let respond: @Sendable (Command) throws -> CommandResult

    init(_ respond: @escaping @Sendable (Command) throws -> CommandResult = { _ in CommandResult(exitCode: 0) }) {
        self.respond = respond
    }

    var commands: [Command] { lock.withLock { recorded } }

    func run(_ command: Command) throws -> CommandResult {
        lock.withLock { recorded.append(command) }
        return try respond(command)
    }
}

/// Echte Werkzeuge, aber nach jedem Kopieren greift `afterCopy` in die Kopie ein.
struct TamperingRunner: CommandRunning {
    let afterCopy: @Sendable (_ destination: URL) throws -> Void

    func run(_ command: Command) throws -> CommandResult {
        let result = try ProcessCommandRunner().run(command)
        if command.executable == "/usr/bin/ditto", let destination = command.arguments.last {
            try afterCopy(URL(fileURLWithPath: destination))
        }
        return result
    }
}

struct FixedSpace: VolumeSpaceProviding {
    let available: Int64
    var total: Int64 = 1 << 30

    func space(at url: URL) throws -> VolumeSpace {
        VolumeSpace(availableBytes: available, totalBytes: total)
    }
}

/// Meldet für den Einhängepunkt den Platz im Image und für alles andere den der Disk.
struct SpaceByPath: VolumeSpaceProviding {
    let mountpoint: URL
    let image: VolumeSpace
    let host: VolumeSpace

    func space(at url: URL) throws -> VolumeSpace {
        url.path == mountpoint.path ? image : host
    }
}

/// Das Werkzeug dieses Systems, nur das Vergrössern scheitert.
final class ResizeRefusingTool: DiskImageTool, @unchecked Sendable {
    private let inner = DiskImageTools.preferred()
    let resizeRequests = Recorded<Int64>()

    var runner: any CommandRunning { inner.runner }

    func create(image: URL, capacityBytes: Int64, volumeName: String, passphrase: String) throws {
        try inner.create(image: image, capacityBytes: capacityBytes, volumeName: volumeName, passphrase: passphrase)
    }

    func attach(image: URL, mountpoint: URL, passphrase: String) throws {
        try inner.attach(image: image, mountpoint: mountpoint, passphrase: passphrase)
    }

    func resize(image: URL, capacityBytes: Int64, passphrase: String) throws {
        resizeRequests.append(capacityBytes)
        throw DiskImageError.unexpectedOutput(tool: "resize")
    }

    func detach(mountpoint: URL) throws {
        try inner.detach(mountpoint: mountpoint)
    }
}

/// Liste, die ein Test und eine Attrappe teilen.
final class Recorded<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    var value: [Value] { lock.withLock { stored } }

    func append(_ element: Value) {
        lock.withLock { stored.append(element) }
    }
}

/// Beide Wege zu einem Disk-Image, für Tests, die mit jedem laufen.
enum ToolKind: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case diskutil
    case hdiutil

    var testDescription: String { rawValue }

    var tool: any DiskImageTool {
        tool(runner: ProcessCommandRunner())
    }

    func tool(runner: any CommandRunning) -> any DiskImageTool {
        switch self {
        case .diskutil: DiskutilImageTool(runner: runner)
        case .hdiutil: HdiutilImageTool(runner: runner)
        }
    }

    var other: ToolKind {
        self == .diskutil ? .hdiutil : .diskutil
    }
}
