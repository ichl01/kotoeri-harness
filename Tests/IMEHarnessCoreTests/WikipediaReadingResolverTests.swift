import Foundation
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import IMEHarnessCore

private final class MockWikiTransport: HTTPTransport, @unchecked Sendable {
    var requestedURLs: [String] = []
    private let responsesByPathFragment: [String: HTTPResponseData]

    init(responsesByPathFragment: [String: HTTPResponseData]) {
        self.responsesByPathFragment = responsesByPathFragment
    }

    func send(_ request: URLRequest) throws -> HTTPResponseData {
        let urlString = request.url?.absoluteString ?? ""
        requestedURLs.append(urlString)
        for (fragment, response) in responsesByPathFragment {
            if urlString.contains(fragment) {
                return response
            }
        }
        return HTTPResponseData(statusCode: 404, body: Data())
    }
}

private final class WikiDummyBackend: DictionarySyncBackend, @unchecked Sendable {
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

@Suite("WikipediaReadingResolver")
struct WikipediaReadingResolverTests {
    @Test("Resolve Kanji and capitalized ASCII terms from Wikipedia summaries and cache misses")
    func resolveAndCache() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let resolver = WikipediaReadingResolver()

        let sohohsaiEncoded = "雙峰祭".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        let transport = MockWikiTransport(responsesByPathFragment: [
            sohohsaiEncoded: HTTPResponseData(
                statusCode: 200,
                body: Data(#"{"extract":"雙峰祭（そうほうさい）は、筑波大学の学園祭である。"}"#.utf8)
            ),
            "Kubernetes": HTTPResponseData(
                statusCode: 200,
                body: Data(#"{"extract":"Kubernetes（クーバネティス、英語: Kubernetes）は、コンテナ化されたアプリケーションのデプロイを自動化するオープンソースシステムである。"}"#.utf8)
            )
        ])

        let first = resolver.resolve(terms: ["雙峰祭", "Kubernetes", "未知の造語"], database: db, transport: transport)
        #expect(first.count == 2)
        #expect(first[0].reading == "そうほうさい")
        #expect(first[0].surface == "雙峰祭")
        #expect(first[1].reading == "くーばねてぃす")
        #expect(first[1].surface == "Kubernetes")
        #expect(transport.requestedURLs.count == 3)

        // Second call must hit SQLite wiki_cache with 0 HTTP requests (including the 404 negative cache)
        let second = resolver.resolve(terms: ["雙峰祭", "Kubernetes", "未知の造語"], database: db, transport: transport)
        #expect(second.count == 2)
        #expect(transport.requestedURLs.count == 3)
    }

    @Test("TermExtractor with --wiki fills gaps alongside RuleBasedExtractor")
    func termExtractorWithWiki() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let sohohsaiEncoded = "雙峰祭".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        let transport = MockWikiTransport(responsesByPathFragment: [
            sohohsaiEncoded: HTTPResponseData(
                statusCode: 200,
                body: Data(#"{"extract":"雙峰祭（そうほうさい）は筑波大学の学園祭。"}"#.utf8)
            )
        ])
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .rule,
            model: "rule-based",
            ollamaBaseURL: "http://127.0.0.1:11434",
            enableWikipediaLookup: false
        )
        let app = CLIApp(database: db, backend: WikiDummyBackend(), config: config, transport: transport, stdinProvider: {
            "雙峰祭でアンティグラビティを紹介する。"
        })

        let out = app.run(arguments: ["kotoeri-harness", "ingest", "-", "--provider", "rule", "--wiki", "--auto-trial"])
        #expect(out.exitCode == 0)

        let entries = try db.listEntries()
        let bySurface = Dictionary(uniqueKeysWithValues: entries.map { ($0.surface, $0) })
        #expect(bySurface["アンティグラビティ"]?.reading == "あんてぃぐらびてぃ")
        #expect(bySurface["雙峰祭"]?.reading == "そうほうさい")
        #expect(bySurface["雙峰祭"]?.status == .trial)
    }

    @Test("Extract ASCII terms adjacent to Japanese particles and fallback to Action API")
    func extractAdjacentASCIIAndActionAPIFallback() throws {
        let resolver = WikipediaReadingResolver()
        let terms = resolver.extractQueryTerms(from: "雙峰祭でKubernetesと筑波大学について話す")
        #expect(terms.contains("雙峰祭"))
        #expect(terms.contains("筑波大学"))
        #expect(terms.contains("Kubernetes"))

        let tsukubaEncoded = "筑波大学".addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        let transport = MockWikiTransport(responsesByPathFragment: [
            "api/rest_v1/page/summary/\(tsukubaEncoded)": HTTPResponseData(
                statusCode: 200,
                body: Data(#"{"extract":"筑波大学 は、つくば市にある大学である。"}"#.utf8)
            ),
            "w/api.php": HTTPResponseData(
                statusCode: 200,
                body: Data(#"{"query":{"pages":{"123":{"extract":"筑波大学（つくばだいがく、英語: University of Tsukuba）は日本の国立大学。"}}}}"#.utf8)
            )
        ])

        let resolved = resolver.resolve(terms: ["筑波大学"], database: nil, transport: transport)
        #expect(resolved.count == 1)
        #expect(resolved[0].reading == "つくばだいがく")
        #expect(resolved[0].surface == "筑波大学")
    }
}
