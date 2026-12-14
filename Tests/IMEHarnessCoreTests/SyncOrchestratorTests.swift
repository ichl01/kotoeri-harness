import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import IMEHarnessCore

private final class MockSyncBackend: DictionarySyncBackend, @unchecked Sendable {
    var syncedEntries: [DictionaryEntry] = []
    var syncCallCount = 0
    var restartCallCount = 0
    var uninstallCallCount = 0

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
            outputPath: dryRun ? nil : "/tmp/mock/ime-harness.dictionarydata",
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
        DiagnosticReport(checks: [
            DiagnosticCheck(name: "mock", passed: true, detail: "OK")
        ])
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

final class SyncOrchestratorTests: XCTestCase {
    func testEndToEndCLIFlow() throws {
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
            stdinProvider: { "Antigravity で ime-harness を開発する。" }
        )

        // 1. Add manual entry without immediate sync
        let addOut = app.run(arguments: ["ime-harness", "add", "てすいち", "テスト単語壱", "--no-sync"])
        XCTAssertEqual(addOut.exitCode, 0)
        XCTAssertEqual(backend.syncCallCount, 0)

        // 2. Ingest from stdin as pending
        let ingestOut = app.run(arguments: ["ime-harness", "ingest", "-"])
        XCTAssertEqual(ingestOut.exitCode, 0)
        XCTAssertTrue(ingestOut.stdout.contains("Ingested 1 candidates"))

        // 3. Approve all pending
        let approveOut = app.run(arguments: ["ime-harness", "approve", "--all"])
        XCTAssertEqual(approveOut.exitCode, 0)
        XCTAssertTrue(approveOut.stdout.contains("Approved 1 pending entries"))

        // 4. Dry-run sync
        let dryRunOut = app.run(arguments: ["ime-harness", "sync", "--dry-run"])
        XCTAssertEqual(dryRunOut.exitCode, 0)
        XCTAssertTrue(dryRunOut.stdout.contains("てすいち,テスト単語壱,普通名詞"))
        XCTAssertTrue(dryRunOut.stdout.contains("あんてぃぐらびてぃ,Antigravity,普通名詞"))

        // 5. Real sync marks entries as synced
        let syncOut = app.run(arguments: ["ime-harness", "sync"])
        XCTAssertEqual(syncOut.exitCode, 0)
        XCTAssertEqual(backend.syncedEntries.count, 2)

        let syncedList = try db.listEntries(status: .synced)
        XCTAssertEqual(syncedList.count, 2)

        // 6. Status and doctor
        let statusOut = app.run(arguments: ["ime-harness", "status"])
        XCTAssertEqual(statusOut.exitCode, 0)
        XCTAssertTrue(statusOut.stdout.contains("synced=2"))

        let doctorOut = app.run(arguments: ["ime-harness", "doctor"])
        XCTAssertEqual(doctorOut.exitCode, 0)

        // 7. Uninstall
        let uninstallOut = app.run(arguments: ["ime-harness", "uninstall"])
        XCTAssertEqual(uninstallOut.exitCode, 0)
        XCTAssertEqual(backend.uninstallCallCount, 1)
    }

    func testPrewarmRunsOnlyForNewlyApprovedEntries() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let backend = MockSyncBackend()
        let prewarmer = MockPrewarmer()
        let orchestrator = SyncOrchestrator(database: db, backend: backend, prewarmer: prewarmer)

        _ = try db.upsertEntry(reading: "てすいち", surface: "テスト単語壱", status: .approved)

        // Dry run with prewarm must not invoke prewarmer
        _ = try orchestrator.syncSpecialty(dryRun: true, restartIME: true, prewarm: true)
        XCTAssertTrue(prewarmer.calls.isEmpty)

        // First real sync prewarms the newly approved entry and restarts IME
        let firstResult = try orchestrator.syncSpecialty(dryRun: false, restartIME: true, prewarm: true)
        XCTAssertEqual(prewarmer.calls.count, 1)
        XCTAssertEqual(prewarmer.calls[0].map(\.surface), ["テスト単語壱"])
        XCTAssertEqual(firstResult.prewarmResult?.warmedCount, 1)
        XCTAssertTrue(firstResult.restartedIME)
        XCTAssertEqual(backend.restartCallCount, 1)

        // Second sync with no newly approved entries does not re-prewarm
        let secondResult = try orchestrator.syncSpecialty(dryRun: false, restartIME: true, prewarm: true)
        XCTAssertEqual(prewarmer.calls.count, 1)
        XCTAssertNil(secondResult.prewarmResult)
    }

    func testPrewarmFailureDoesNotFailSync() throws {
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
        let out = app.run(arguments: ["ime-harness", "sync", "--prewarm"])
        XCTAssertEqual(out.exitCode, 0)
        XCTAssertTrue(out.stdout.contains("Prewarm failed (skipped)"))

        let synced = try db.listEntries(status: .synced)
        XCTAssertEqual(synced.count, 1)
        XCTAssertEqual(backend.restartCallCount, 1)
    }
}
