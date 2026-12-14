import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import IMEHarnessCore

private final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    var lastRequest: URLRequest?
    var nextResponse: HTTPResponseData

    init(nextResponse: HTTPResponseData) {
        self.nextResponse = nextResponse
    }

    func send(_ request: URLRequest) throws -> HTTPResponseData {
        lastRequest = request
        return nextResponse
    }
}

final class TermExtractorTests: XCTestCase {
    func testParseCandidatesJSONStripsCodeFences() throws {
        let raw = """
        ```json
        [
          {"reading": "めかぶら", "surface": "Mecabra", "pos": "普通名詞", "confidence": 0.92},
          {"reading": "つくば", "surface": "筑波", "pos": "地名", "confidence": 0.88}
        ]
        ```
        """
        let candidates = try TermExtractor.parseCandidatesJSON(from: raw)
        XCTAssertEqual(candidates.count, 2)
        XCTAssertEqual(candidates[0].surface, "Mecabra")
        XCTAssertEqual(candidates[1].pos, "地名")
    }

    func testExtractFromOllamaResponse() throws {
        let responseJSON = """
        {
          "message": {
            "role": "assistant",
            "content": "[{\\"reading\\":\\"ことえり\\",\\"surface\\":\\"ことえり\\",\\"pos\\":\\"固有名詞\\",\\"confidence\\":0.9}]"
          }
        }
        """
        let transport = MockHTTPTransport(
            nextResponse: HTTPResponseData(statusCode: 200, body: Data(responseJSON.utf8))
        )
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .ollama,
            model: "qwen2.5:7b",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        let extractor = TermExtractor(config: config, transport: transport)
        let items = try extractor.extract(from: "macOS のことえりについて")
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].reading, "ことえり")
        XCTAssertEqual(transport.lastRequest?.url?.absoluteString, "http://127.0.0.1:11434/api/chat")
    }

    func testMissingAPIKeyThrowsForOpenAI() {
        let transport = MockHTTPTransport(nextResponse: HTTPResponseData(statusCode: 200, body: Data()))
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .openai,
            model: "gpt-4o-mini",
            ollamaBaseURL: "http://127.0.0.1:11434",
            openAIAPIKey: nil
        )
        let extractor = TermExtractor(config: config, transport: transport)
        XCTAssertThrowsError(try extractor.extract(from: "テスト")) { error in
            XCTAssertEqual(error as? ExtractorError, .missingAPIKey("OPENAI_API_KEY"))
        }
    }
}
