import Foundation
import IMEHarnessCore

let config = HarnessConfig.load()
let backend = SpecialtyDictionarySyncer()
let app = CLIApp(
    databaseProvider: { try HarnessDatabase(path: config.databasePath) },
    backend: backend,
    config: config
)
let output = app.run(arguments: CommandLine.arguments)
if !output.stdout.isEmpty {
    FileHandle.standardOutput.write(Data(output.stdout.utf8))
}
if !output.stderr.isEmpty {
    FileHandle.standardError.write(Data(output.stderr.utf8))
}
exit(output.exitCode)
