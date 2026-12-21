import Foundation
import Testing
@testable import LatchFoldEngine

private let image = URL(fileURLWithPath: "/tmp/x/data.sparsebundle")
private let mountpoint = URL(fileURLWithPath: "/tmp/x/Tax 2026")
private let passphrase = "0123456789abcdef"

/// Die Passphrase darf in keinem Argument stehen, nur in der Eingabe.
private func expectNoSecretInArguments(_ commands: [Command]) {
    #expect(!commands.flatMap(\.arguments).contains { $0.contains(passphrase) })
    #expect(!commands.map(\.executable).contains { $0.contains(passphrase) })
}

@Suite struct DiskImageToolsTests {
    @Test(arguments: [(0, "1m"), (1, "1m"), (1_048_576, "1m"), (1_048_577, "2m"), (1_073_741_824, "1024m")])
    func sizeIsRoundedUpToWholeMebibytes(bytes: Int64, expected: String) {
        #expect(DiskImageTools.sizeArgument(forBytes: bytes) == expected)
    }

    @Test func toolPaths() {
        #expect(SystemTool.diskutil == "/usr/sbin/diskutil")
        #expect(SystemTool.hdiutil == "/usr/bin/hdiutil")
        #expect(SystemTool.newfsAPFS == "/sbin/newfs_apfs")
        #expect(SystemTool.ditto == "/usr/bin/ditto")
        for path in [SystemTool.diskutil, SystemTool.hdiutil, SystemTool.newfsAPFS, SystemTool.ditto] {
            #expect(FileManager.default.isExecutableFile(atPath: path))
        }
    }

    @Test func prefersDiskutilWhereTheSubcommandExists() {
        let runner = ScriptedRunner()
        #expect(DiskImageTools.preferred(runner: runner) is DiskutilImageTool)
        #expect(runner.commands == [Command(executable: "/usr/sbin/diskutil", arguments: ["image"])])
    }

    @Test func fallsBackToHdiutilOnOlderSystems() {
        let unknownVerb = ScriptedRunner { _ in
            CommandResult(exitCode: 1, errorOutput: "diskutil: did not recognize verb \"image\"")
        }
        #expect(DiskImageTools.preferred(runner: unknownVerb) is HdiutilImageTool)
        let broken = ScriptedRunner { _ in throw ScriptedRunner.Unavailable() }
        #expect(DiskImageTools.preferred(runner: broken) is HdiutilImageTool)
    }

    /// Auf diesem System gibt es `diskutil image`.
    @Test func detectsTheToolOfThisSystem() throws {
        let probe = try ProcessCommandRunner().run(Command(executable: SystemTool.diskutil, arguments: ["image"]))
        let preferred = DiskImageTools.preferred()
        #expect((preferred is DiskutilImageTool) == (probe.exitCode == 0))
        #expect(preferred.runner is ProcessCommandRunner)
    }

    @Test func renamesAVolumeWithDiskutil() throws {
        let runner = ScriptedRunner()
        try HdiutilImageTool(runner: runner).renameVolume(at: mountpoint, to: "New Name")
        #expect(runner.commands == [
            Command(executable: "/usr/sbin/diskutil", arguments: ["rename", "/tmp/x/Tax 2026", "New Name"]),
        ])
    }

    @Test func unknownFailureCarriesToolExitCodeAndTrimmedMessage() {
        let runner = ScriptedRunner { _ in CommandResult(exitCode: 1, errorOutput: "  no such volume\n") }
        #expect(throws: DiskImageError.commandFailed(tool: "diskutil", exitCode: 1, message: "no such volume")) {
            try DiskutilImageTool(runner: runner).renameVolume(at: mountpoint, to: "x")
        }
    }

    @Test func runCheckedReturnsTheResultOnSuccess() throws {
        let runner = ScriptedRunner { _ in CommandResult(exitCode: 0, output: "fine") }
        let result = try runner.runChecked(Command(executable: "/bin/echo", arguments: []))
        #expect(result.output == "fine")
    }

    @Test func runnerFailuresAreNotSwallowed() {
        let runner = ScriptedRunner { _ in throw ScriptedRunner.Unavailable() }
        #expect(throws: ScriptedRunner.Unavailable.self) {
            try HdiutilImageTool(runner: runner).detach(mountpoint: mountpoint)
        }
    }
}

@Suite struct HdiutilImageToolTests {
    let runner = ScriptedRunner()
    var tool: HdiutilImageTool { HdiutilImageTool(runner: runner) }

    /// `hdiutil` liest bis zum Nullbyte.
    private var terminatedPassphrase: Data { Data(passphrase.utf8) + Data([0]) }

    @Test func create() throws {
        try tool.create(image: image, capacityBytes: 3 << 20, volumeName: "Tax 2026", passphrase: passphrase)
        #expect(runner.commands == [Command(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "create", "-type", "SPARSEBUNDLE", "-encryption", "AES-256", "-stdinpass", "-fs", "APFS",
                "-size", "3m", "-volname", "Tax 2026", "-imagekey", "sparse-band-size=2048",
                "/tmp/x/data.sparsebundle",
            ],
            input: terminatedPassphrase
        )])
        expectNoSecretInArguments(runner.commands)
    }

    @Test func attach() throws {
        try tool.attach(image: image, mountpoint: mountpoint, passphrase: passphrase)
        #expect(runner.commands == [Command(
            executable: "/usr/bin/hdiutil",
            arguments: [
                "attach", "/tmp/x/data.sparsebundle", "-mountpoint", "/tmp/x/Tax 2026",
                "-nobrowse", "-owners", "on", "-stdinpass",
            ],
            input: terminatedPassphrase
        )])
        expectNoSecretInArguments(runner.commands)
    }

    @Test func resize() throws {
        try tool.resize(image: image, capacityBytes: 5 << 20, passphrase: passphrase)
        #expect(runner.commands == [Command(
            executable: "/usr/bin/hdiutil",
            arguments: ["resize", "-size", "5m", "-stdinpass", "/tmp/x/data.sparsebundle"],
            input: terminatedPassphrase
        )])
        expectNoSecretInArguments(runner.commands)
    }

    /// Ohne `-force`, und ohne Eingabe.
    @Test func detach() throws {
        try tool.detach(mountpoint: mountpoint)
        #expect(runner.commands == [
            Command(executable: "/usr/bin/hdiutil", arguments: ["info", "-plist"]),
            Command(executable: "/usr/bin/hdiutil", arguments: ["detach", "/tmp/x/Tax 2026"]),
        ])
    }

    @Test func classifiesKnownFailures() {
        #expect(HdiutilImageTool.busyExitCode == 16)
        let busy = CommandResult(exitCode: 16, errorOutput: "hdiutil: couldn't unmount \"disk5\" - Resource busy")
        #expect(HdiutilImageTool.classify(busy) == .inUse)
        let wrong = CommandResult(exitCode: 1, errorOutput: "hdiutil: attach failed - Authentication error")
        #expect(HdiutilImageTool.classify(wrong) == .wrongPassphrase)
        #expect(HdiutilImageTool.classify(CommandResult(exitCode: 1, errorOutput: "no such file")) == nil)
    }

    @Test func busyDetachIsReportedAsInUse() {
        let busy = ScriptedRunner { _ in CommandResult(exitCode: 16, errorOutput: "Resource busy") }
        #expect(throws: DiskImageError.inUse) { try HdiutilImageTool(runner: busy).detach(mountpoint: mountpoint) }
    }

    @Test func wrongPassphraseIsReported() {
        let wrong = ScriptedRunner { _ in CommandResult(exitCode: 1, errorOutput: "attach failed - Authentication error") }
        #expect(throws: DiskImageError.wrongPassphrase) {
            try HdiutilImageTool(runner: wrong).attach(image: image, mountpoint: mountpoint, passphrase: passphrase)
        }
    }

    @Test func otherFailureIsReportedWithItsText() {
        let failing = ScriptedRunner { _ in CommandResult(exitCode: 1, errorOutput: "hdiutil: create failed - File exists\n") }
        #expect(throws: DiskImageError.commandFailed(
            tool: "hdiutil", exitCode: 1, message: "hdiutil: create failed - File exists"
        )) {
            try HdiutilImageTool(runner: failing)
                .create(image: image, capacityBytes: 1, volumeName: "x", passphrase: passphrase)
        }
    }
}

@Suite struct DiskutilImageToolTests {
    private let createArguments = [
        "image", "create", "blank", "--encrypt", "--stdinpass", "--format", "UDSB",
        "--size", "3m", "--fs", "None", "/tmp/x/data.sparsebundle",
    ]
    private let attachRawArguments = ["image", "attach", "--stdinpass", "--nobrowse", "--noMount", "/tmp/x/data.sparsebundle"]

    private func create(with runner: ScriptedRunner) throws {
        try DiskutilImageTool(runner: runner)
            .create(image: image, capacityBytes: 3 << 20, volumeName: "Tax 2026", passphrase: passphrase)
    }

    /// Anlegen ohne Dateisystem, anschliessen ohne Einhängen, für den Benutzer formatieren, abhängen.
    @Test func createFormatsTheVolumeForTheUser() throws {
        let runner = ScriptedRunner { command in
            CommandResult(exitCode: 0, output: command.arguments.contains("--noMount") ? "/dev/disk77\n" : "")
        }
        try create(with: runner)
        let secret = Data(passphrase.utf8)
        #expect(runner.commands == [
            Command(executable: "/usr/sbin/diskutil", arguments: createArguments, input: secret),
            Command(executable: "/usr/sbin/diskutil", arguments: attachRawArguments, input: secret),
            Command(
                executable: "/sbin/newfs_apfs",
                arguments: ["-U", String(getuid()), "-G", String(getgid()), "-v", "Tax 2026", "/dev/disk77"]
            ),
            Command(executable: "/usr/sbin/diskutil", arguments: ["eject", "/dev/disk77"]),
        ])
        expectNoSecretInArguments(runner.commands)
    }

    @Test func createStopsWhenNoDeviceIsReported() {
        let runner = ScriptedRunner { _ in CommandResult(exitCode: 0, output: "nothing useful") }
        #expect(throws: DiskImageError.unexpectedOutput(tool: "diskutil")) { try create(with: runner) }
        #expect(runner.commands.count == 2)
    }

    /// Scheitert das Formatieren, wird das Gerät trotzdem abgehängt, und gemeldet wird das Formatieren.
    @Test func createEjectsTheDeviceWhenFormattingFails() {
        let runner = ScriptedRunner { command in
            if command.executable == "/sbin/newfs_apfs" { return CommandResult(exitCode: 1, errorOutput: "format failed") }
            return CommandResult(exitCode: 0, output: "/dev/disk77")
        }
        #expect(throws: DiskImageError.commandFailed(tool: "newfs_apfs", exitCode: 1, message: "format failed")) {
            try create(with: runner)
        }
        #expect(runner.commands.last?.arguments == ["eject", "/dev/disk77"])
    }

    @Test func createReportsAFailedEject() {
        let runner = ScriptedRunner { command in
            if command.arguments.first == "eject" { return CommandResult(exitCode: 1, errorOutput: "eject failed") }
            return CommandResult(exitCode: 0, output: "/dev/disk77")
        }
        #expect(throws: DiskImageError.commandFailed(tool: "diskutil", exitCode: 1, message: "eject failed")) {
            try create(with: runner)
        }
    }

    @Test func createStopsAtTheFirstFailure() {
        let runner = ScriptedRunner { _ in CommandResult(exitCode: 1, errorOutput: "disk full") }
        #expect(throws: DiskImageError.commandFailed(tool: "diskutil", exitCode: 1, message: "disk full")) {
            try create(with: runner)
        }
        #expect(runner.commands.count == 1)
    }

    @Test func attach() throws {
        let runner = ScriptedRunner()
        try DiskutilImageTool(runner: runner).attach(image: image, mountpoint: mountpoint, passphrase: passphrase)
        #expect(runner.commands == [Command(
            executable: "/usr/sbin/diskutil",
            arguments: [
                "image", "attach", "--stdinpass", "--nobrowse", "--mountPoint", "/tmp/x/Tax 2026",
                "--mountOptions", "owners", "/tmp/x/data.sparsebundle",
            ],
            input: Data(passphrase.utf8)
        )])
        expectNoSecretInArguments(runner.commands)
    }

    @Test func resize() throws {
        let runner = ScriptedRunner()
        try DiskutilImageTool(runner: runner).resize(image: image, capacityBytes: 5 << 20, passphrase: passphrase)
        #expect(runner.commands == [Command(
            executable: "/usr/sbin/diskutil",
            arguments: ["image", "resize", "--stdinpass", "--size", "5m", "/tmp/x/data.sparsebundle"],
            input: Data(passphrase.utf8)
        )])
        expectNoSecretInArguments(runner.commands)
    }

    @Test func detach() throws {
        let runner = ScriptedRunner()
        try DiskutilImageTool(runner: runner).detach(mountpoint: mountpoint)
        #expect(runner.commands == [
            Command(executable: "/usr/bin/hdiutil", arguments: ["info", "-plist"]),
            Command(executable: "/usr/sbin/diskutil", arguments: ["eject", "/tmp/x/Tax 2026"]),
        ])
    }

    @Test(arguments: [
        ("/dev/disk5\n", "/dev/disk5"),
        ("/dev/disk12  \tGUID_partition_scheme\n/dev/disk12s1\tApple_APFS\n", "/dev/disk12"),
        ("  /dev/disk7", "/dev/disk7"),
    ])
    func findsTheDeviceNode(output: String, expected: String) {
        #expect(DiskutilImageTool.deviceNode(in: output) == expected)
    }

    @Test(arguments: ["", "\n", "Error: something", "/Volumes/x", "disk5"])
    func rejectsOutputWithoutDeviceNode(output: String) {
        #expect(DiskutilImageTool.deviceNode(in: output) == nil)
    }

    @Test func classifiesKnownFailures() {
        let wrong = CommandResult(exitCode: 1, errorOutput: "Error: Incorrect passphrase")
        #expect(DiskutilImageTool.classify(wrong) == .wrongPassphrase)
        let dissented = CommandResult(exitCode: 1, errorOutput: "Unmount was dissented by PID 45145 (/bin/zsh)")
        #expect(DiskutilImageTool.classify(dissented) == .inUse)
        let busy = CommandResult(exitCode: 1, errorOutput: "Unmount of disk6 failed: at least one volume could not be unmounted")
        #expect(DiskutilImageTool.classify(busy) == .inUse)
        #expect(DiskutilImageTool.classify(CommandResult(exitCode: 1, errorOutput: "Failed to find disk")) == nil)
    }

    /// "Volume failed to eject" gibt sich nach einem Augenblick: erneut versuchen, beim Anlegen
    /// wie beim Aushängen.
    @Test(arguments: [true, false])
    func retriesAnEjectThatFailsForAMoment(whileCreating: Bool) throws {
        let failures = Countdown(2)
        let runner = ScriptedRunner { command in
            if command.arguments.first == "eject", failures.take() {
                return CommandResult(exitCode: 1, errorOutput: "Volume failed to eject")
            }
            return CommandResult(exitCode: 0, output: "/dev/disk77")
        }
        if whileCreating {
            try create(with: runner)
        } else {
            try DiskutilImageTool(runner: runner).detach(mountpoint: mountpoint)
        }
        #expect(runner.commands.filter { $0.arguments.first == "eject" }.count == 3)
    }

    @Test func givesUpOnAnEjectThatKeepsFailing() {
        let runner = ScriptedRunner { command in
            if command.arguments.first == "eject" { return CommandResult(exitCode: 1, errorOutput: "Volume failed to eject") }
            return CommandResult(exitCode: 0, output: "/dev/disk77")
        }
        #expect(throws: DiskImageError.commandFailed(tool: "diskutil", exitCode: 1, message: "Volume failed to eject")) {
            try create(with: runner)
        }
        #expect(runner.commands.filter { $0.arguments.first == "eject" }.count == DiskutilImageTool.ejectAttempts)
    }

    @Test func busyEjectIsReportedAsInUse() {
        let busy = ScriptedRunner { _ in CommandResult(exitCode: 1, errorOutput: "Unmount was dissented by PID 1") }
        #expect(throws: DiskImageError.inUse) { try DiskutilImageTool(runner: busy).detach(mountpoint: mountpoint) }
    }
}

/// Zählt von `count` herunter: `take()` ist wahr, solange noch etwas übrig war.
private final class Countdown: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int

    init(_ count: Int) { self.count = count }

    func take() -> Bool {
        lock.withLock {
            guard count > 0 else { return false }
            count -= 1
            return true
        }
    }
}

/// Das Werkzeug löst das Volume, scheitert aber am Gerät: das Image darf nicht entschlüsselt
/// am System hängen bleiben.
@Suite struct PartialDetachTests {
    private let mountpoint = URL(fileURLWithPath: "/tmp/x/Tax 2026")
    private let image = URL(fileURLWithPath: "/tmp/x/Tax 2026.latchfold/data.sparsebundle")

    private static func listing(device: String, mountpoint: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>images</key><array>
          <dict><key>image-path</key><string>/tmp/other.sparsebundle</string></dict>
          <dict><key>image-path</key><string>/tmp/x/Tax 2026.latchfold/data.sparsebundle</string>
            <key>system-entities</key><array>
              <dict><key>dev-entry</key><string>\(device)s1</string></dict>
              <dict><key>dev-entry</key><string>\(device)</string></dict>
              <dict><key>dev-entry</key><string>/dev/disk9s1</string>
                <key>mount-point</key><string>\(mountpoint)</string></dict>
            </array></dict>
        </array></dict></plist>
        """
    }

    @Test func readsDevicesAndMountpointsFromTheListing() {
        let attached = AttachedImages(listing: Self.listing(device: "/dev/disk7", mountpoint: "/tmp/x/Tax 2026"))
        #expect(attached.images == [.init(
            path: "/tmp/x/Tax 2026.latchfold/data.sparsebundle", device: "/dev/disk7", mountpoints: ["/tmp/x/Tax 2026"]
        )])
        #expect(attached.device(ofImage: image) == "/dev/disk7")
        #expect(attached.device(ofImage: URL(fileURLWithPath: "/tmp/other.sparsebundle")) == nil)
        #expect(attached.device(mountedAt: mountpoint) == "/dev/disk7")
        #expect(attached.device(mountedAt: URL(fileURLWithPath: "/tmp/x/Other")) == nil)
        #expect(AttachedImages(listing: "").images.isEmpty)
        #expect(AttachedImages(listing: "<plist><array/></plist>").images.isEmpty)
    }

    /// Antwortet auf die Liste mit einem angeschlossenen Image, auf das Aushängen mit "belegt"
    /// und auf das Abhängen des Geräts mit `ejectExitCode`.
    private func runner(listed: Bool = true, ejectExitCode: Int32 = 0) -> ScriptedRunner {
        let listing = Self.listing(device: "/dev/disk7", mountpoint: mountpoint.path)
        return ScriptedRunner { command in
            switch command.arguments {
            case ["info", "-plist"]: listed ? CommandResult(exitCode: 0, output: listing) : CommandResult(exitCode: 1)
            case ["detach", "/dev/disk7"]: CommandResult(exitCode: ejectExitCode, errorOutput: "busy")
            default: CommandResult(exitCode: 16, errorOutput: "Unmount was dissented by PID 1")
            }
        }
    }

    /// Der Ordner im Test ist nie eingehängt: genau die Lage nach einem halben Aushängen.
    @Test(arguments: ToolKind.allCases)
    func ejectsTheDeviceWhenOnlyTheVolumeWasReleased(kind: ToolKind) throws {
        let runner = runner()
        try kind.tool(runner: runner).detach(mountpoint: mountpoint)
        #expect(runner.commands.last == Command(executable: "/usr/bin/hdiutil", arguments: ["detach", "/dev/disk7"]))
        #expect(runner.commands.count == 3)
    }

    @Test func givesUpAfterAFewAttemptsWhenTheDeviceStaysBusy() {
        let runner = runner(ejectExitCode: 16)
        #expect(throws: DiskImageError.inUse) { try HdiutilImageTool(runner: runner).detach(mountpoint: mountpoint) }
        #expect(runner.commands.filter { $0.arguments == ["detach", "/dev/disk7"] }.count == AttachedImages.ejectAttempts)
    }

    @Test func otherFailuresOfTheEjectAreReported() {
        let runner = runner(ejectExitCode: 1)
        #expect(throws: DiskImageError.commandFailed(tool: "hdiutil", exitCode: 1, message: "busy")) {
            try HdiutilImageTool(runner: runner).detach(mountpoint: mountpoint)
        }
    }

    @Test func withoutAKnownDeviceItStaysInUse() {
        let runner = runner(listed: false)
        #expect(throws: DiskImageError.inUse) { try HdiutilImageTool(runner: runner).detach(mountpoint: mountpoint) }
        #expect(runner.commands.count == 2)
    }

    /// Ein Gerät, das von einem früheren Versuch noch hängt, wird über sein Image gefunden.
    @Test func leftoverDeviceIsFoundByItsImageAndDetached() throws {
        let attached = runner()
        #expect(HdiutilImageTool(runner: attached).isAttached(image: image))
        try HdiutilImageTool(runner: attached).detachDevice(ofImage: image)
        #expect(attached.commands.last == Command(executable: "/usr/bin/hdiutil", arguments: ["detach", "/dev/disk7"]))

        let busy = runner(ejectExitCode: 16)
        #expect(throws: DiskImageError.inUse) { try HdiutilImageTool(runner: busy).detachDevice(ofImage: image) }

        // Hängt nichts, geschieht nichts.
        let nothing = runner(listed: false)
        #expect(!HdiutilImageTool(runner: nothing).isAttached(image: image))
        try HdiutilImageTool(runner: nothing).detachDevice(ofImage: image)
        #expect(nothing.commands.count == 2)
    }

    /// Mit echten Images: das Aushängen wird durch ein blosses Lösen des Volumes ersetzt und
    /// meldet "belegt". Danach darf das Image nicht mehr angeschlossen sein.
    @Test(arguments: ToolKind.allCases)
    func realImageIsFullyDetached(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let secret = String(repeating: "ab", count: 32)
            let image = sandbox.url("data.sparsebundle")
            let mountpoint = sandbox.url("Half")
            try FileManager.default.createDirectory(at: mountpoint, withIntermediateDirectories: false)
            try kind.tool.create(image: image, capacityBytes: 64 << 20, volumeName: "Half", passphrase: secret)
            try kind.tool.attach(image: image, mountpoint: mountpoint, passphrase: secret)

            let listing = { try ProcessCommandRunner().run(Command(executable: "/usr/bin/hdiutil", arguments: ["info", "-plist"])).output }
            #expect(AttachedImages(listing: try listing()).device(mountedAt: mountpoint) != nil)

            let halfway = ScriptedRunner { command in
                let real = ProcessCommandRunner()
                guard command.arguments == ["detach", mountpoint.path] || command.arguments == ["eject", mountpoint.path]
                else { return try real.run(command) }
                _ = try real.run(Command(executable: "/usr/sbin/diskutil", arguments: ["unmount", mountpoint.path]))
                return CommandResult(exitCode: 16, errorOutput: "Unmount was dissented by PID 1")
            }
            try kind.tool(runner: halfway).detach(mountpoint: mountpoint)

            #expect(!MountTable.isMountpoint(mountpoint))
            #expect(try !listing().contains(sandbox.root.lastPathComponent))
        }
    }
}

/// Echte Images, mit beiden Werkzeugen.
@Suite(.serialized) struct DiskImageIntegrationTests {
    private let secret = String(repeating: "ab", count: 32)

    @Test(arguments: ToolKind.allCases)
    func createAttachWriteDetach(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let tool = kind.tool
            let image = sandbox.url("data.sparsebundle")
            let mountpoint = sandbox.url("Mounted Folder")
            try FileManager.default.createDirectory(at: mountpoint, withIntermediateDirectories: false)

            try tool.create(image: image, capacityBytes: 64 << 20, volumeName: "Mounted Folder", passphrase: secret)
            #expect(exists(image.appendingPathComponent("bands")))
            #expect(!MountTable.isMountpoint(mountpoint))

            try tool.attach(image: image, mountpoint: mountpoint, passphrase: secret)
            #expect(MountTable.isMountpoint(mountpoint))
            let values = try mountpoint.resourceValues(forKeys: [.volumeNameKey, .volumeIsBrowsableKey])
            #expect(values.volumeName == "Mounted Folder")
            #expect(values.volumeIsBrowsable == false)

            // Das Volume gehört dem Benutzer, und Besitzer gelten wie auf der Systemdisk.
            let attributes = try FileManager.default.attributesOfItem(atPath: mountpoint.path)
            #expect((attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid())
            let file = mountpoint.appendingPathComponent("note.txt")
            try Data(Sandbox.marker.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

            try tool.detach(mountpoint: mountpoint)
            #expect(!MountTable.isMountpoint(mountpoint))
            try #expect(FileManager.default.contentsOfDirectory(atPath: mountpoint.path).isEmpty)

            // Das andere Werkzeug öffnet dasselbe Image mit derselben Passphrase.
            try kind.other.tool.attach(image: image, mountpoint: mountpoint, passphrase: secret)
            #expect(try Data(contentsOf: file) == Data(Sandbox.marker.utf8))
            let reread = try FileManager.default.attributesOfItem(atPath: file.path)
            #expect(reread[.posixPermissions] as? Int == 0o600)
            try kind.other.tool.detach(mountpoint: mountpoint)
        }
    }

    @Test(arguments: ToolKind.allCases)
    func wrongPassphraseAndBusyVolume(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let tool = kind.tool
            let image = sandbox.url("data.sparsebundle")
            let mountpoint = sandbox.url("Busy")
            try FileManager.default.createDirectory(at: mountpoint, withIntermediateDirectories: false)
            try tool.create(image: image, capacityBytes: 64 << 20, volumeName: "Busy", passphrase: secret)

            #expect(throws: DiskImageError.wrongPassphrase) {
                try tool.attach(image: image, mountpoint: mountpoint, passphrase: String(repeating: "cd", count: 32))
            }
            #expect(!MountTable.isMountpoint(mountpoint))

            try tool.attach(image: image, mountpoint: mountpoint, passphrase: secret)
            let file = mountpoint.appendingPathComponent("held.txt")
            try Data("x".utf8).write(to: file)
            let handle = try FileHandle(forReadingFrom: file)
            #expect(throws: DiskImageError.inUse) { try tool.detach(mountpoint: mountpoint) }
            #expect(MountTable.isMountpoint(mountpoint))
            try handle.close()

            try tool.renameVolume(at: mountpoint, to: "Renamed")
            #expect(try URL(fileURLWithPath: mountpoint.path).resourceValues(forKeys: [.volumeNameKey]).volumeName == "Renamed")
            try tool.detach(mountpoint: mountpoint)
            #expect(!MountTable.isMountpoint(mountpoint))
        }
    }

    @Test(arguments: ToolKind.allCases)
    func failuresOfTheRealToolAreReported(kind: ToolKind) throws {
        try withSandbox { sandbox in
            let missing = sandbox.url("missing.sparsebundle")
            #expect(throws: DiskImageError.self) {
                try kind.tool.attach(image: missing, mountpoint: sandbox.root, passphrase: secret)
            }
            #expect(throws: DiskImageError.self) { try kind.tool.detach(mountpoint: sandbox.url("not mounted")) }
        }
    }
}
