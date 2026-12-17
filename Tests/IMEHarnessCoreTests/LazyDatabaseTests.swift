import Foundation
import Testing
@testable import IMEHarnessCore

private struct FailingSyncBackend: DictionarySyncBackend {
    func sync(entries: [DictionaryEntry], dryRun: Bool, restartIME: Bool) throws -> SyncResult {
        SyncResult(
            route: .specialty,
            entryCount: entries.count,
            skippedCount: 0,
            dryRun: dryRun,
            replacedExisting: false,
            restartedIME: false,
            outputPath: nil,
            csvPreview: nil,
            message: "mock"
        )
    }

    func uninstall() throws -> String { "mock" }

    func diagnose() -> DiagnosticReport {
        DiagnosticReport(checks: [DiagnosticCheck(name: "mock", passed: true, detail: "ok")])
    }
}

private enum UnwritableDatabaseError: Error, LocalizedError {
    case permissionDenied
    var errorDescription: String? { "Unwritable Application Support directory" }
}

@Suite("LazyDatabaseTests")
struct LazyDatabaseTests {
    @Test("Non-DB commands succeed without invoking databaseProvider")
    func nonDBCommandsDoNotOpenDatabase() throws {
        var providerCallCount = 0
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kotoeri-harness-lazydb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = HarnessConfig(
            databasePath: "/nonexistent/readonly/harness.db",
            provider: .rule,
            model: "test",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        let app = CLIApp(
            databaseProvider: {
                providerCallCount += 1
                throw UnwritableDatabaseError.permissionDenied
            },
            backend: FailingSyncBackend(),
            config: config
        )

        let versionOut = app.run(arguments: ["kotoeri-harness", "--version"])
        #expect(versionOut.exitCode == 0)
        #expect(versionOut.stdout.contains("kotoeri-harness"))

        let helpOut = app.run(arguments: ["kotoeri-harness", "--help"])
        #expect(helpOut.exitCode == 0)
        #expect(helpOut.stdout.contains("Usage:"))

        let doctorOut = app.run(arguments: ["kotoeri-harness", "doctor"])
        #expect(doctorOut.exitCode == 0)
        #expect(doctorOut.stdout.contains("[OK] mock"))

        let servicePrintOut = app.run(arguments: ["kotoeri-harness", "service", "install", "--print-only"])
        #expect(servicePrintOut.exitCode == 0)

        let inspectOut = app.run(arguments: ["kotoeri-harness", "inspect-learning", "--dir", tempDir.path])
        #expect(inspectOut.exitCode == 0)
        #expect(inspectOut.stdout.contains("Directory: \(tempDir.path)"))

        #expect(providerCallCount == 0)

        // DB-requiring command triggers databaseProvider and surfaces its error cleanly.
        let listOut = app.run(arguments: ["kotoeri-harness", "list"])
        #expect(listOut.exitCode == 1)
        #expect(listOut.stderr.contains("Unwritable Application Support directory"))
        #expect(providerCallCount == 1)
    }

    @Test("Database open failure includes the database path")
    func databaseOpenFailureIncludesPath() throws {
        let regularFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("kotoeri-harness-file-\(UUID().uuidString)")
        try Data("x".utf8).write(to: regularFile)
        defer { try? FileManager.default.removeItem(at: regularFile) }

        let invalidDBPath = regularFile.appendingPathComponent("harness.db").path
        do {
            _ = try HarnessDatabase(path: invalidDBPath)
            Issue.record("Expected HarnessDatabase(path:) to throw when parent is a regular file")
        } catch {
            #expect(error.localizedDescription.contains(invalidDBPath))
        }
    }
}
