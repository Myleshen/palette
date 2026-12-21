import Foundation
import PaletteCore

func writeLine(_ line: String, to handle: FileHandle) {
    handle.write(Data((line + "\n").utf8))
}

let exitCode = PaletteCLI.run(
    arguments: Array(CommandLine.arguments.dropFirst()),
    handleSignals: true,
    stdout: { writeLine($0, to: .standardOutput) },
    stderr: { writeLine($0, to: .standardError) }
)
exit(exitCode)
