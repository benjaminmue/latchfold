import Foundation
import Testing
@testable import LatchFoldEngine

@Suite struct CommandTests {
    @Test func defaults() {
        let command = Command(executable: "/bin/echo", arguments: ["a"])
        #expect(command.executable == "/bin/echo")
        #expect(command.arguments == ["a"])
        #expect(command.input == nil)
        #expect(Command.maximumInputLength == 4096)
        #expect(CommandResult(exitCode: 3) == CommandResult(exitCode: 3, output: "", errorOutput: ""))
    }

    @Test func keepsExplicitValues() {
        let command = Command(executable: "/bin/cat", arguments: [], input: Data([1]))
        #expect(command.input == Data([1]))
        let result = CommandResult(exitCode: 0, output: "out", errorOutput: "err")
        #expect(result.output == "out")
        #expect(result.errorOutput == "err")
    }
}

@Suite struct ProcessCommandRunnerTests {
    let runner = ProcessCommandRunner()

    private func shell(_ script: String, input: Data? = nil) throws -> CommandResult {
        try runner.run(Command(executable: "/bin/sh", arguments: ["-c", script], input: input))
    }

    @Test func capturesOutputAndSuccess() throws {
        let result = try runner.run(Command(executable: "/bin/echo", arguments: ["hello", "world"]))
        #expect(result == CommandResult(exitCode: 0, output: "hello world\n", errorOutput: ""))
    }

    @Test func capturesErrorOutputAndExitCode() throws {
        let result = try shell("echo out; echo err >&2; exit 16")
        #expect(result == CommandResult(exitCode: 16, output: "out\n", errorOutput: "err\n"))
    }

    @Test func passesInputOnStandardInput() throws {
        let input = Data("secret\0".utf8)
        let result = try runner.run(Command(executable: "/usr/bin/xxd", arguments: ["-p"], input: input))
        #expect(result.output == "73656372657400\n")
    }

    @Test func withoutInputTheToolReadsNothing() throws {
        #expect(try runner.run(Command(executable: "/bin/cat", arguments: [])).output == "")
    }

    @Test func acceptsInputUpToTheLimit() throws {
        let input = Data(repeating: 0x61, count: Command.maximumInputLength)
        #expect(try shell("wc -c | tr -d ' '", input: input).output == "4096\n")
    }

    @Test func rejectsLongerInput() {
        let input = Data(repeating: 0x61, count: Command.maximumInputLength + 1)
        #expect(throws: CommandError.inputTooLong(4097)) { try shell("cat", input: input) }
    }

    /// Ein Werkzeug, das endet, ohne die Eingabe zu lesen, darf den Aufrufer nicht stören.
    @Test func toolThatIgnoresItsInputIsHarmless() throws {
        let result = try runner.run(Command(executable: "/usr/bin/true", arguments: [], input: Data("secret".utf8)))
        #expect(result.exitCode == 0)
    }

    /// Mehr Ausgabe, als in den Puffer einer Pipe passt, auf beiden Kanälen zugleich.
    @Test func largeOutputOnBothChannelsDoesNotBlock() throws {
        let result = try shell("head -c 300000 /dev/zero | tr '\\0' 'e' >&2; head -c 300000 /dev/zero | tr '\\0' 'o'")
        #expect(result.exitCode == 0)
        #expect(result.output.count == 300_000)
        #expect(result.errorOutput.count == 300_000)
    }

    @Test func missingExecutableThrows() {
        #expect(throws: (any Error).self) {
            try runner.run(Command(executable: "/nonexistent/tool", arguments: []))
        }
    }

    /// Nichts aus der Umgebung des Aufrufers erreicht das Werkzeug.
    @Test func environmentIsFixed() throws {
        #expect(ProcessCommandRunner.environment == ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"])
        let lines = try runner.run(Command(executable: "/usr/bin/env", arguments: [])).output.split(separator: "\n")
        #expect(lines.contains("LC_ALL=C"))
        #expect(lines.contains("PATH=/usr/bin:/bin:/usr/sbin:/sbin"))
        #expect(!lines.contains { $0.hasPrefix("HOME=") || $0.hasPrefix("USER=") })
    }

    /// Argumente gehen unverändert durch, ohne Shell dazwischen.
    @Test func argumentsAreNotInterpreted() throws {
        let result = try runner.run(Command(executable: "/bin/echo", arguments: ["$HOME; rm -rf *", "a b"]))
        #expect(result.output == "$HOME; rm -rf * a b\n")
    }
}
