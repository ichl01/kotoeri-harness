import Foundation
import Testing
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

@Suite("TermExtractor")
struct TermExtractorTests {
    @Test("Strip markdown code fences when parsing candidates")
    func parseCandidatesJSONStripsCodeFences() throws {
        let raw = """
        ```json
        [
          {"reading": "めかぶら", "surface": "Mecabra", "pos": "普通名詞", "confidence": 0.92},
          {"reading": "つくば", "surface": "筑波", "pos": "地名", "confidence": 0.88}
        ]
        ```
        """
        let candidates = try TermExtractor.parseCandidatesJSON(from: raw)
        #expect(candidates.count == 2)
        #expect(candidates[0].surface == "Mecabra")
        #expect(candidates[1].pos == "地名")
    }

    @Test("Extract candidates from Ollama chat response")
    func extractFromOllamaResponse() throws {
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
        #expect(items.count == 1)
        #expect(items[0].reading == "ことえり")
        #expect(transport.lastRequest?.url?.absoluteString == "http://127.0.0.1:11434/api/chat")
    }

    @Test("Throw missingAPIKey when OpenAI key is nil")
    func missingAPIKeyThrowsForOpenAI() {
        let transport = MockHTTPTransport(nextResponse: HTTPResponseData(statusCode: 200, body: Data()))
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .openai,
            model: "gpt-4o-mini",
            ollamaBaseURL: "http://127.0.0.1:11434",
            openAIAPIKey: nil
        )
        let extractor = TermExtractor(config: config, transport: transport)
        #expect(throws: ExtractorError.missingAPIKey("OPENAI_API_KEY")) {
            try extractor.extract(from: "テスト")
        }
    }
}
