import Foundation

/// Disk-Images über `hdiutil`. Der Weg für macOS 14 bis 26.
public struct HdiutilImageTool: DiskImageTool {
    /// Exit-Code von `hdiutil detach`, solange ein Prozess das Volume benutzt (EBUSY).
    static let busyExitCode: Int32 = 16

    /// Grösse eines Bands in Sektoren zu 512 Byte, also 1 MiB. `hdiutil` belegt jedes berührte
    /// Band ganz. Mit der Vorgabe von 8 MiB belegt ein leeres Image rund 30 MB, so rund 10 MB.
    static let bandSizeSectors = 2048

    public let runner: any CommandRunning

    public init(runner: any CommandRunning = ProcessCommandRunner()) {
        self.runner = runner
    }

    public func create(image: URL, capacityBytes: Int64, volumeName: String, passphrase: String) throws {
        try run(
            [
                "create", "-type", "SPARSEBUNDLE", "-encryption", "AES-256", "-stdinpass", "-fs", "APFS",
                "-size", DiskImageTools.sizeArgument(forBytes: capacityBytes), "-volname", volumeName,
                "-imagekey", "sparse-band-size=\(Self.bandSizeSectors)", image.path,
            ],
            passphrase: passphrase
        )
    }

    public func attach(image: URL, mountpoint: URL, passphrase: String) throws {
        try run(
            ["attach", image.path, "-mountpoint", mountpoint.path, "-nobrowse", "-owners", "on", "-stdinpass"],
            passphrase: passphrase
        )
    }

    public func resize(image: URL, capacityBytes: Int64, passphrase: String) throws {
        try run(
            ["resize", "-size", DiskImageTools.sizeArgument(forBytes: capacityBytes), "-stdinpass", image.path],
            passphrase: passphrase
        )
    }

    public func detach(mountpoint: URL) throws {
        try detachCompletely(mountpoint: mountpoint) {
            try run(["detach", mountpoint.path], passphrase: nil)
        }
    }

    /// `hdiutil` liest die Passphrase bis zum ersten Nullbyte.
    private func run(_ arguments: [String], passphrase: String?) throws {
        let input = passphrase.map { Data($0.utf8) + Data([0]) }
        try runner.runChecked(
            Command(executable: SystemTool.hdiutil, arguments: arguments, input: input),
            classify: Self.classify
        )
    }

    static func classify(_ result: CommandResult) -> DiskImageError? {
        if result.exitCode == busyExitCode { return .inUse }
        if result.errorOutput.contains("Authentication error") { return .wrongPassphrase }
        return nil
    }
}
