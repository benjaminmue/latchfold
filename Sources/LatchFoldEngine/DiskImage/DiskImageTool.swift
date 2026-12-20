import Foundation

public enum DiskImageError: Error, Equatable, Sendable {
    /// Aushängen gescheitert, weil ein Prozess noch eine Datei oder sein Arbeitsverzeichnis im
    /// Volume hält. Nichts wird erzwungen, der Aufrufer versucht es später erneut.
    case inUse
    /// Die Passphrase passt nicht zum Image.
    case wrongPassphrase
    case commandFailed(tool: String, exitCode: Int32, message: String)
    /// Das Werkzeug hat Erfolg gemeldet, aber nicht die erwartete Ausgabe geliefert.
    case unexpectedOutput(tool: String)
}

/// Verschlüsselte Sparse Bundles anlegen, einhängen und aushängen.
///
/// Zwei Umsetzungen: `diskutil image` und `hdiutil`. macOS 27 kündigt `hdiutil` als veraltet an,
/// ältere Systeme kennen `diskutil image` nicht. Die Passphrase geht immer über die
/// Standardeingabe.
public protocol DiskImageTool: Sendable {
    var runner: any CommandRunning { get }

    /// Legt ein AES-256-Sparse-Bundle mit einem APFS-Volume an. Das Volume gehört dem Benutzer.
    func create(image: URL, capacityBytes: Int64, volumeName: String, passphrase: String) throws
    /// Hängt das Volume am Ordner `mountpoint` ein, ohne dass Finder es als Laufwerk zeigt.
    /// Besitzer und Rechte der Dateien gelten wie auf der Systemdisk.
    func attach(image: URL, mountpoint: URL, passphrase: String) throws
    /// Vergrössert ein nicht eingehängtes Image samt seinem Dateisystem.
    func resize(image: URL, capacityBytes: Int64, passphrase: String) throws
    /// Hängt aus, ohne zu erzwingen. Wirft `DiskImageError.inUse`, solange etwas offen ist.
    func detach(mountpoint: URL) throws
}

extension DiskImageTool {
    /// Benennt ein eingehängtes Volume um. Finder zeigt den Namen des Volumes, nicht den des
    /// Ordners, an dem es hängt.
    func renameVolume(at mountpoint: URL, to name: String) throws {
        try runner.runChecked(
            Command(executable: SystemTool.diskutil, arguments: ["rename", mountpoint.path, name])
        )
    }
}

/// Pfade der Systemwerkzeuge.
enum SystemTool {
    static let diskutil = "/usr/sbin/diskutil"
    static let hdiutil = "/usr/bin/hdiutil"
    static let newfsAPFS = "/sbin/newfs_apfs"
    static let ditto = "/usr/bin/ditto"
}

public enum DiskImageTools {
    /// Wählt zur Laufzeit: `diskutil image`, wo es das Unterkommando gibt, sonst `hdiutil`.
    public static func preferred(runner: any CommandRunning = ProcessCommandRunner()) -> any DiskImageTool {
        let probe = try? runner.run(Command(executable: SystemTool.diskutil, arguments: ["image"]))
        return probe?.exitCode == 0 ? DiskutilImageTool(runner: runner) : HdiutilImageTool(runner: runner)
    }

    /// Grösse für die Werkzeuge: ganze Mebibyte, aufgerundet, mindestens eines.
    static func sizeArgument(forBytes bytes: Int64) -> String {
        let mebibyte: Int64 = 1 << 20
        return "\(max((bytes + mebibyte - 1) / mebibyte, 1))m"
    }
}

extension CommandRunning {
    /// Führt aus und verlangt Exit 0. `classify` übersetzt bekannte Fehlerbilder des Werkzeugs,
    /// alles andere wird zu `commandFailed` mit dessen Fehlertext.
    @discardableResult
    func runChecked(
        _ command: Command,
        classify: (CommandResult) -> DiskImageError? = { _ in nil }
    ) throws -> CommandResult {
        let result = try run(command)
        guard result.exitCode != 0 else { return result }
        throw classify(result) ?? DiskImageError.commandFailed(
            tool: URL(fileURLWithPath: command.executable).lastPathComponent,
            exitCode: result.exitCode,
            message: result.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}
