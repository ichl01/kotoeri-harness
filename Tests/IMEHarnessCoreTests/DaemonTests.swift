import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import IMEHarnessCore

private final class DaemonMockBackend: DictionarySyncBackend, @unchecked Sendable {
    var syncedEntries: [DictionaryEntry] = []

    func sync(entries: [DictionaryEntry], dryRun: Bool, restartIME: Bool) throws -> SyncResult {
        if !dryRun {
            syncedEntries = entries
        }
        return SyncResult(
            route: .specialty,
            entryCount: entries.count,
            skippedCount: 0,
            dryRun: dryRun,
            replacedExisting: true,
            restartedIME: !dryRun && restartIME,
            outputPath: nil,
            csvPreview: nil,
            message: "Synced \(entries.count) entries."
        )
    }

    func uninstall() throws -> String { "ok" }
    func diagnose() -> DiagnosticReport { DiagnosticReport(checks: []) }
}

private struct DaemonMockLearningReader: LearningDBReader {
    let entries: [LearnedEntry]
    func readLearnedEntries() throws -> [LearnedEntry] { entries }
}

private final class DaemonMockTransport: HTTPTransport, @unchecked Sendable {
    let responseData: Data
    init(responseData: Data) { self.responseData = responseData }
    func send(_ request: URLRequest) throws -> HTTPResponseData {
        HTTPResponseData(statusCode: 200, body: responseData)
    }
}

@Suite("Phase 2 Daemon")
struct DaemonTests {
    @Test("ClipboardFilter accepts short terms and rejects URLs, secrets, and long text")
    func clipboardFilterBehavior() {
        #expect(ClipboardFilter.shouldAccept("  双峰祭  ") == "双峰祭")
        #expect(ClipboardFilter.shouldAccept("Antigravity") == "Antigravity")

        #expect(ClipboardFilter.shouldAccept("a") == nil)
        #expect(ClipboardFilter.shouldAccept("https://example.com/path") == nil)
        #expect(ClipboardFilter.shouldAccept("user@example.com") == nil)
        #expect(ClipboardFilter.shouldAccept("AKIAIOSFODNN7EXAMPLE") == nil)
        #expect(ClipboardFilter.shouldAccept("eyJhbGciOiJIUzI1NiJ9.abc.def") == nil)
        #expect(ClipboardFilter.shouldAccept("sk-proj-1234567890abcdef") == nil)
        #expect(ClipboardFilter.shouldAccept("abcdef1234567890abcdef") == nil)
        #expect(ClipboardFilter.shouldAccept(String(repeating: "あ", count: 401)) == nil)
        #expect(ClipboardFilter.shouldAccept("1\n2\n3\n4\n5\n6") == nil)
    }

    @Test("IngestHTTPHandler handles health, CORS, POST /ingest, and errors")
    func ingestHTTPHandlerRoutes() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let handler = IngestHTTPHandler(database: db)

        let health = handler.handle(IngestHTTPRequest(method: "GET", path: "/health"))
        #expect(health.statusCode == 200)
        #expect(String(data: health.body, encoding: .utf8)?.contains("\"ok\"") == true)

        let cors = handler.handle(IngestHTTPRequest(method: "OPTIONS", path: "/ingest"))
        #expect(cors.statusCode == 204)

        let bad = handler.handle(IngestHTTPRequest(method: "POST", path: "/ingest", body: Data("{}".utf8)))
        #expect(bad.statusCode == 400)

        let firstPayload = Data("{\"text\":\"雙峰祭の実行委員会\",\"source\":\"browser\"}".utf8)
        let first = handler.handle(IngestHTTPRequest(method: "POST", path: "/ingest", body: firstPayload))
        #expect(first.statusCode == 200)
        #expect(String(data: first.body, encoding: .utf8)?.contains("\"duplicate\":false") == true)

        let second = handler.handle(IngestHTTPRequest(method: "POST", path: "/ingest", body: firstPayload))
        #expect(second.statusCode == 200)
        #expect(String(data: second.body, encoding: .utf8)?.contains("\"duplicate\":true") == true)

        let notFound = handler.handle(IngestHTTPRequest(method: "GET", path: "/unknown"))
        #expect(notFound.statusCode == 404)
    }

    @Test("DaemonBatchProcessor processes queued events, classifies trial/approved, and syncs")
    func daemonBatchProcessorEndToEnd() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let backend = DaemonMockBackend()
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .gemini,
            model: "gemini-2.5-flash",
            ollamaBaseURL: "http://127.0.0.1:11434",
            geminiAPIKey: "test-key"
        )
        let geminiJSON = Data("""
        {
          "candidates": [{
            "content": {
              "parts": [{
                "text": "[{\\"reading\\":\\"そうほうさい\\",\\"surface\\":\\"雙峰祭\\",\\"pos\\":\\"普通名詞\\",\\"confidence\\":0.95},{\\"reading\\":\\"てすとたんご\\",\\"surface\\":\\"テスト単語\\",\\"pos\\":\\"普通名詞\\",\\"confidence\\":0.72}]"
              }]
            }
          }]
        }
        """.utf8)

        _ = try db.recordEventIfNew(sourceKind: .browser, rawText: "雙峰祭について")
        _ = try db.recordEventIfNew(sourceKind: .clipboard, rawText: "テスト単語")

        let processor = DaemonBatchProcessor(
            database: db,
            backend: backend,
            learningDBReader: DaemonMockLearningReader(entries: []),
            config: config,
            transport: DaemonMockTransport(responseData: geminiJSON)
        )

        let res = try processor.runOnce()
        #expect(res.processedEvents == 2)
        #expect(res.addedCandidates == 2)
        #expect(res.synced == true)
        #expect(backend.syncedEntries.count == 2)

        let entries = try db.listEntries()
        let bySurface = Dictionary(uniqueKeysWithValues: entries.map { ($0.surface, $0) })
        #expect(bySurface["雙峰祭"]?.status == .synced)
        #expect(bySurface["テスト単語"]?.status == .trial)
        #expect(try db.listUnprocessedEvents().isEmpty)
    }

    @Test("CLI daemon --once runs single batch and exits cleanly")
    func cliDaemonOnce() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let backend = DaemonMockBackend()
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .rule,
            model: "rule-based",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        _ = try db.recordEventIfNew(sourceKind: .clipboard, rawText: "筑波大学（つくばだいがく）")

        let app = CLIApp(
            database: db,
            backend: backend,
            learningDBReader: DaemonMockLearningReader(entries: []),
            config: config
        )
        let out = app.run(arguments: ["kotoeri-harness", "daemon", "--once"])
        #expect(out.exitCode == 0)
        #expect(out.stdout.contains("events=1, added=1"))
        #expect(out.stdout.contains("synced=true"))
    }
}
