import Foundation
import IMEHarnessCore

let config = HarnessConfig.load()
do {
    let database = try HarnessDatabase(path: config.databasePath)
    let backend = SpecialtyDictionarySyncer()
    let app = CLIApp(database: database, backend: backend, config: config)
    let output = app.run(arguments: CommandLine.arguments)
    if !output.stdout.isEmpty {
        FileHandle.standardOutput.write(Data(output.stdout.utf8))
    }
    if !output.stderr.isEmpty {
        FileHandle.standardError.write(Data(output.stderr.utf8))
    }
    exit(output.exitCode)
} catch {
    FileHandle.standardError.write(Data("Fatal error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
