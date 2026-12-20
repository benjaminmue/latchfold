import Foundation
import os

/// Aufruf eines Systemwerkzeugs.
public struct Command: Equatable, Sendable {
    /// Grösste Eingabe, die sicher in den Puffer einer Pipe passt.
    public static let maximumInputLength = 4096

    /// Absoluter Pfad. Es wird nie über `PATH` gesucht.
    public let executable: String
    public let arguments: [String]
    /// Geht an die Standardeingabe. Der einzige Weg für Geheimnisse: Argumente und Umgebung
    /// eines Prozesses kann jeder andere Prozess des Benutzers lesen.
    public let input: Data?

    public init(executable: String, arguments: [String], input: Data? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.input = input
    }
}

public struct CommandResult: Equatable, Sendable {
    public let exitCode: Int32
    public let output: String
    public let errorOutput: String

    public init(exitCode: Int32, output: String = "", errorOutput: String = "") {
        self.exitCode = exitCode
        self.output = output
        self.errorOutput = errorOutput
    }
}

public enum CommandError: Error, Equatable, Sendable {
    case inputTooLong(Int)
}

/// Führt Systemwerkzeuge aus. Hinter einem Protokoll, damit sich die Aufrufe ohne echte
/// Disk-Images prüfen lassen.
public protocol CommandRunning: Sendable {
    func run(_ command: Command) throws -> CommandResult
}

/// Startet das Werkzeug als Kindprozess und wartet auf sein Ende.
public struct ProcessCommandRunner: CommandRunning {
    /// Feste Umgebung: nichts aus der Umgebung der App erreicht das Werkzeug, und die Meldungen
    /// kommen auf Englisch, weil die Fehlererkennung ihren Text liest.
    static let environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]

    public init() {}

    public func run(_ command: Command) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        process.environment = Self.environment

        let output = Pipe()
        let errorOutput = Pipe()
        process.standardOutput = output
        process.standardError = errorOutput
        process.standardInput = try inputHandle(for: command.input)

        try process.run()

        // Beide Ausgaben gleichzeitig lesen. Sonst blockiert ein Werkzeug, das viel auf die
        // Fehlerausgabe schreibt, während hier noch die Standardausgabe gelesen wird.
        // Ein eigener Thread statt einer Dispatch-Queue: sind alle Threads des Pools mit
        // wartenden Aufrufen belegt, käme ein Block dort nie an die Reihe.
        let collectedErrors = OSAllocatedUnfairLock(initialState: Data())
        let errorsDone = DispatchGroup()
        errorsDone.enter()
        Thread.detachNewThread {
            let data = errorOutput.fileHandleForReading.readDataToEndOfFile()
            collectedErrors.withLock { $0 = data }
            errorsDone.leave()
        }
        let collectedOutput = output.fileHandleForReading.readDataToEndOfFile()
        errorsDone.wait()
        process.waitUntilExit()

        return CommandResult(
            exitCode: process.terminationStatus,
            output: String(decoding: collectedOutput, as: UTF8.self),
            errorOutput: String(decoding: collectedErrors.withLock { $0 }, as: UTF8.self)
        )
    }

    /// Die Eingabe liegt schon vor dem Start vollständig in der Pipe, das Schreibende ist zu.
    /// Ein Werkzeug, das sofort endet, kann so kein SIGPIPE in der App auslösen.
    private func inputHandle(for input: Data?) throws -> FileHandle {
        guard let input else { return .nullDevice }
        guard input.count <= Command.maximumInputLength else {
            throw CommandError.inputTooLong(input.count)
        }
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: input)
        try pipe.fileHandleForWriting.close()
        return pipe.fileHandleForReading
    }
}
