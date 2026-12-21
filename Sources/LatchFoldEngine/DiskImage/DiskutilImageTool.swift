import Foundation

/// Disk-Images über `diskutil image`. Der Weg ab dem System, das `hdiutil` als veraltet meldet.
public struct DiskutilImageTool: DiskImageTool {
    public let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessCommandRunner()) {
        self.runner = runner
    }

    /// `diskutil image create` legt das Volume mit Besitzer root an, der Benutzer könnte darin
    /// nicht schreiben. Deshalb entsteht das Image ohne Dateisystem, wird ohne Einhängen
    /// angeschlossen und mit `newfs_apfs` für den Benutzer formatiert.
    public func create(image: URL, capacityBytes: Int64, volumeName: String, passphrase: String) throws {
        try run(
            [
                "image", "create", "blank", "--encrypt", "--stdinpass", "--format", "UDSB",
                "--size", DiskImageTools.sizeArgument(forBytes: capacityBytes), "--fs", "None", image.path,
            ],
            passphrase: passphrase
        )
        let attached = try run(
            ["image", "attach", "--stdinpass", "--nobrowse", "--noMount", image.path], passphrase: passphrase
        )
        guard let device = Self.deviceNode(in: attached.output) else {
            throw DiskImageError.unexpectedOutput(tool: "diskutil")
        }
        // Das Gerät wird in jedem Fall wieder abgehängt. Der Fehler des Formatierens geht vor.
        let formatted = Result {
            try runner.runChecked(Command(
                executable: SystemTool.newfsAPFS,
                arguments: ["-U", String(getuid()), "-G", String(getgid()), "-v", volumeName, device]
            ))
        }
        let ejected = Result { try eject(device) }
        _ = try formatted.get()
        _ = try ejected.get()
    }

    public func attach(image: URL, mountpoint: URL, passphrase: String) throws {
        try run(
            [
                "image", "attach", "--stdinpass", "--nobrowse", "--mountPoint", mountpoint.path,
                "--mountOptions", "owners", image.path,
            ],
            passphrase: passphrase
        )
    }

    public func resize(image: URL, capacityBytes: Int64, passphrase: String) throws {
        try run(
            ["image", "resize", "--stdinpass", "--size", DiskImageTools.sizeArgument(forBytes: capacityBytes), image.path],
            passphrase: passphrase
        )
    }

    /// Ausgeworfen wird über das Gerät des Volumes. `diskutil eject` sucht einen Pfad Byte für
    /// Byte in der Liste der eingehängten Volumes, und dort steht er in der Schreibweise der
    /// Disk: liegt der Ordner in einem Ordner, dessen Umlaut als ein Zeichen gespeichert ist,
    /// fände das Werkzeug den Pfad nicht, den `Process` ihm zerlegt übergibt. Hängt nichts am
    /// Ordner, bekommt das Werkzeug den Pfad und meldet den Fehler selbst.
    public func detach(mountpoint: URL) throws {
        try detachCompletely(mountpoint: mountpoint) {
            try eject(MountTable.device(mountedAt: mountpoint) ?? mountpoint.path)
        }
    }

    /// `diskutil eject` meldet mitunter "Volume failed to eject", solange das System das frisch
    /// gelöste Volume noch hält (Spotlight, fseventsd). Das gibt sich nach einem Augenblick,
    /// deshalb wenige Versuche mit Pause. Andere Fehler kommen sofort.
    private func eject(_ target: String) throws {
        for attempt in 1 ... Self.ejectAttempts {
            do {
                try run(["eject", target], passphrase: nil)
                return
            } catch let DiskImageError.commandFailed(_, _, message)
                where message.contains(Self.transientEjectFailure) && attempt < Self.ejectAttempts {
                Thread.sleep(forTimeInterval: Self.ejectPause)
            }
        }
    }

    static let ejectAttempts = 5
    static let ejectPause: TimeInterval = 1
    static let transientEjectFailure = "failed to eject"

    @discardableResult
    private func run(_ arguments: [String], passphrase: String?) throws -> CommandResult {
        try runner.runChecked(
            Command(executable: SystemTool.diskutil, arguments: arguments, input: passphrase.map { Data($0.utf8) }),
            classify: Self.classify
        )
    }

    /// Erstes Wort der Ausgabe von `image attach`, zum Beispiel `/dev/disk5`.
    static func deviceNode(in output: String) -> String? {
        let first = output.split(whereSeparator: \.isWhitespace).first.map(String.init)
        return first?.hasPrefix("/dev/disk") == true ? first : nil
    }

    /// `diskutil` kennt für ein belegtes Volume keinen eigenen Exit-Code, nur den Text.
    static func classify(_ result: CommandResult) -> DiskImageError? {
        if result.errorOutput.contains("Incorrect passphrase") { return .wrongPassphrase }
        if result.errorOutput.contains("dissented") || result.errorOutput.contains("could not be unmounted") {
            return .inUse
        }
        return nil
    }
}
