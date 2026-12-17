import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import IMEHarnessCore

private final class FailingHTTPTransport: HTTPTransport, @unchecked Sendable {
    struct UnexpectedCallError: Error {}
    var callCount = 0

    func send(_ request: URLRequest) throws -> HTTPResponseData {
        callCount += 1
        throw UnexpectedCallError()
    }
}

private final class DummySyncBackend: DictionarySyncBackend, @unchecked Sendable {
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
            message: "ok"
        )
    }

    func uninstall() throws -> String { "ok" }
    func diagnose() -> DiagnosticReport { DiagnosticReport(checks: []) }
}

@Suite("RuleBasedExtractor")
struct RuleBasedExtractorTests {
    @Test("Extract ruby-annotated terms and katakana compounds")
    func extractRubyAndKatakanaTerms() {
        let extractor = RuleBasedExtractor()
        let text = """
        筑波大学（つくばだいがく）で Antigravity(あんてぃぐらびてぃ) とスティーブ・ジョブズやアンティグラビティについて調べる。
        """
        let candidates = extractor.extract(from: text)
        let pairs = Set(candidates.map { "\($0.reading):\($0.surface)" })

        #expect(pairs.contains("つくばだいがく:筑波大学"))
        #expect(pairs.contains("あんてぃぐらびてぃ:Antigravity"))
        #expect(pairs.contains("すてぃーぶじょぶず:スティーブ・ジョブズ"))
        #expect(pairs.contains("あんてぃぐらびてぃ:アンティグラビティ"))
    }

    @Test("Strip URLs, code blocks, emails, and long tokens")
    func stripNoiseBeforeExtraction() {
        let extractor = RuleBasedExtractor()
        let text = """
        参考: https://example.com/カタカナパス/テスト
        連絡先: user@example.com
        鍵: abcdefghijklmnop1234567890
        ```swift
        let テストコード = "カタカナコードブロック"
        ```
        """
        let candidates = extractor.extract(from: text)
        #expect(candidates.isEmpty)
    }

    @Test("CLI ingest with --provider rule performs zero HTTP requests")
    func cliIngestRuleProviderUsesNoHTTP() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let transport = FailingHTTPTransport()
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .auto,
            model: "auto",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        let app = CLIApp(
            database: db,
            backend: DummySyncBackend(),
            config: config,
            transport: transport,
            stdinProvider: { "筑波大学（つくばだいがく）でアンティグラビティを使う" }
        )

        let out = app.run(arguments: ["kotoeri-harness", "ingest", "-", "--provider", "rule"])
        #expect(out.exitCode == 0)
        #expect(transport.callCount == 0)
        #expect(out.stdout.contains("Ingested 2 candidates"))

        let pending = try db.listEntries(status: .pending)
        #expect(pending.count == 2)
    }
}
