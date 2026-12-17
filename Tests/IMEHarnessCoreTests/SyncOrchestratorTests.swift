import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import IMEHarnessCore

private final class MockSyncBackend: DictionarySyncBackend, @unchecked Sendable {
    var syncedEntries: [DictionaryEntry] = []
    var syncCallCount = 0
    var restartCallCount = 0
    var uninstallCallCount = 0
    var includeWarningCheck = false

    func sync(entries: [DictionaryEntry], dryRun: Bool, restartIME: Bool) throws -> SyncResult {
        syncCallCount += 1
        if !dryRun {
            syncedEntries = entries
        }
        let generated = CSVGenerator.generate(from: entries)
        return SyncResult(
            route: .specialty,
            entryCount: generated.includedCount,
            skippedCount: generated.skippedEntries.count,
            dryRun: dryRun,
            replacedExisting: true,
            restartedIME: !dryRun && restartIME,
            outputPath: dryRun ? nil : "/tmp/mock/kotoeri-harness.dictionarydata",
            csvPreview: dryRun ? generated.csv : nil,
            message: dryRun
                ? "Dry run: \(generated.includedCount) entries ready."
                : "Synced \(generated.includedCount) entries."
        )
    }

    func restartIME() throws {
        restartCallCount += 1
    }

    func uninstall() throws -> String {
        uninstallCallCount += 1
        return "Uninstalled mock dictionary."
    }

    func diagnose() -> DiagnosticReport {
        var checks = [
            DiagnosticCheck(name: "mock", passed: true, detail: "OK")
        ]
        if includeWarningCheck {
            checks.append(DiagnosticCheck(
                name: "autocorrection",
                passed: true,
                warning: true,
                detail: "JIMPrefAutocorrectionKey is ON."
            ))
        }
        return DiagnosticReport(checks: checks)
    }
}

private final class StubHTTPTransport: HTTPTransport, @unchecked Sendable {
    let body: Data
    init(body: Data) { self.body = body }
    func send(_ request: URLRequest) throws -> HTTPResponseData {
        HTTPResponseData(statusCode: 200, body: body)
    }
}

private final class MockPrewarmer: DictionaryPrewarmer, @unchecked Sendable {
    var calls: [[DictionaryEntry]] = []
    var shouldThrow = false

    struct MockError: LocalizedError {
        var errorDescription: String? { "simulated prewarm error" }
    }

    func prewarm(entries: [DictionaryEntry], dictionaryPath: String?) throws -> PrewarmResult {
        calls.append(entries)
        if shouldThrow {
            throw MockError()
        }
        return PrewarmResult(
            attemptedCount: entries.count,
            warmedCount: entries.count,
            skipped: false,
            message: "Prewarmed \(entries.count) entries."
        )
    }
}

@Suite("SyncOrchestrator and CLI")
struct SyncOrchestratorTests {
    @Test("End-to-end CLI flow")
    func endToEndCLIFlow() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let backend = MockSyncBackend()
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .ollama,
            model: "qwen2.5:7b",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        let ollamaBody = Data("""
        {"message":{"content":"[{\\"reading\\":\\"あんてぃぐらびてぃ\\",\\"surface\\":\\"Antigravity\\",\\"pos\\":\\"固有名詞\\",\\"confidence\\":0.95}]"}}
        """.utf8)
        let app = CLIApp(
            database: db,
            backend: backend,
            config: config,
            transport: StubHTTPTransport(body: ollamaBody),
            stdinProvider: { "Antigravity で kotoeri-harness を開発する。" }
        )

        let addOut = app.run(arguments: ["kotoeri-harness", "add", "てすいち", "テスト単語壱", "--no-sync"])
        #expect(addOut.exitCode == 0)
        #expect(backend.syncCallCount == 0)

        let ingestOut = app.run(arguments: ["kotoeri-harness", "ingest", "-"])
        #expect(ingestOut.exitCode == 0)
        #expect(ingestOut.stdout.contains("Ingested 1 candidates"))

        let approveOut = app.run(arguments: ["kotoeri-harness", "approve", "--all"])
        #expect(approveOut.exitCode == 0)
        #expect(approveOut.stdout.contains("Approved 1 pending entries"))

        let dryRunOut = app.run(arguments: ["kotoeri-harness", "sync", "--dry-run"])
        #expect(dryRunOut.exitCode == 0)
        #expect(dryRunOut.stdout.contains("てすいち,テスト単語壱,普通名詞"))
        #expect(dryRunOut.stdout.contains("あんてぃぐらびてぃ,Antigravity,普通名詞"))

        let syncOut = app.run(arguments: ["kotoeri-harness", "sync"])
        #expect(syncOut.exitCode == 0)
        #expect(backend.syncedEntries.count == 2)

        let syncedList = try db.listEntries(status: .synced)
        #expect(syncedList.count == 2)

        let statusOut = app.run(arguments: ["kotoeri-harness", "status"])
        #expect(statusOut.exitCode == 0)
        #expect(statusOut.stdout.contains("synced=2"))

        let doctorOut = app.run(arguments: ["kotoeri-harness", "doctor"])
        #expect(doctorOut.exitCode == 0)

        let uninstallOut = app.run(arguments: ["kotoeri-harness", "uninstall"])
        #expect(uninstallOut.exitCode == 0)
        #expect(backend.uninstallCallCount == 1)
    }

    @Test("Prewarm runs only for newly approved entries with pre- and post-restart")
    func prewarmRunsOnlyForNewlyApprovedEntries() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let backend = MockSyncBackend()
        let prewarmer = MockPrewarmer()
        let orchestrator = SyncOrchestrator(database: db, backend: backend, prewarmer: prewarmer)

        _ = try db.upsertEntry(reading: "てすいち", surface: "テスト単語壱", status: .approved)

        _ = try orchestrator.syncSpecialty(dryRun: true, restartIME: true, prewarm: true)
        #expect(prewarmer.calls.isEmpty)

        let firstResult = try orchestrator.syncSpecialty(dryRun: false, restartIME: true, prewarm: true)
        #expect(prewarmer.calls.count == 1)
        #expect(prewarmer.calls[0].map(\.surface) == ["テスト単語壱"])
        #expect(firstResult.prewarmResult?.warmedCount == 1)
        #expect(firstResult.restartedIME)
        // Stopped before prewarm to avoid lock contention, then restarted after prewarm
        #expect(backend.restartCallCount == 2)

        // Second sync with no newly approved entries skips prewarm with explanation
        let secondResult = try orchestrator.syncSpecialty(dryRun: false, restartIME: true, prewarm: true)
        #expect(prewarmer.calls.count == 1)
        #expect(secondResult.prewarmResult?.skipped == true)
        #expect(secondResult.prewarmResult?.message.contains("use --prewarm-all") == true)

        // --prewarm-all includes already-synced entries
        let allResult = try orchestrator.syncSpecialty(dryRun: false, restartIME: true, prewarm: false, prewarmAll: true)
        #expect(prewarmer.calls.count == 2)
        #expect(allResult.prewarmResult?.warmedCount == 1)
        #expect(allResult.prewarmResult?.skipped == false)
    }

    @Test("Prewarm failure degrades gracefully without failing sync")
    func prewarmFailureDoesNotFailSync() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let backend = MockSyncBackend()
        let prewarmer = MockPrewarmer()
        prewarmer.shouldThrow = true
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .ollama,
            model: "qwen2.5:7b",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        let app = CLIApp(database: db, backend: backend, prewarmer: prewarmer, config: config)

        _ = try db.upsertEntry(reading: "めかぶら", surface: "Mecabra", status: .approved)
        let out = app.run(arguments: ["kotoeri-harness", "sync", "--prewarm"])
        #expect(out.exitCode == 0)
        #expect(out.stdout.contains("Prewarm failed (skipped)"))

        let synced = try db.listEntries(status: .synced)
        #expect(synced.count == 1)
        #expect(backend.restartCallCount == 2)
    }

    @Test("Doctor prints WARN label while exiting with 0")
    func doctorWarningKeepsExitCodeZero() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let backend = MockSyncBackend()
        backend.includeWarningCheck = true
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .ollama,
            model: "qwen2.5:7b",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        let app = CLIApp(database: db, backend: backend, config: config)

        let out = app.run(arguments: ["kotoeri-harness", "doctor"])
        #expect(out.exitCode == 0)
        #expect(out.stdout.contains("[WARN] autocorrection:"))
    }
}
