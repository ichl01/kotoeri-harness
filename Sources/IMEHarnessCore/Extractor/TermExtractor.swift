import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPResponseData: Sendable {
    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) throws -> HTTPResponseData
}

public enum ExtractorError: Error, LocalizedError, Equatable {
    case emptyInput
    case providerUnavailable(String)
    case missingAPIKey(String)
    case invalidEndpointURL(String)
    case httpError(Int, String)
    case invalidResponseFormat(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Input text is empty."
        case .providerUnavailable(let detail):
            return detail
        case .missingAPIKey(let envName):
            return "Missing API key. Set \(envName) or configure config.json."
        case .invalidEndpointURL(let url):
            return "Invalid LLM endpoint URL: \(url)"
        case .httpError(let status, let body):
            return "LLM HTTP error (\(status)): \(body)"
        case .invalidResponseFormat(let detail):
            return "Failed to parse LLM response: \(detail)"
        }
    }
}

public final class URLSessionHTTPTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init(timeoutSeconds: TimeInterval = 60) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        self.session = URLSession(configuration: config)
    }

    private final class TransferBox: @unchecked Sendable {
        var data: Data?
        var response: URLResponse?
        var error: Error?
    }

    public func send(_ request: URLRequest) throws -> HTTPResponseData {
        let semaphore = DispatchSemaphore(value: 0)
        let box = TransferBox()

        let task = session.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()

        if let error = box.error {
            throw error
        }
        guard let http = box.response as? HTTPURLResponse else {
            throw ExtractorError.invalidResponseFormat("Non-HTTP response")
        }
        return HTTPResponseData(statusCode: http.statusCode, body: box.data ?? Data())
    }
}

public final class TermExtractor {
    private let config: HarnessConfig
    private let transport: HTTPTransport

    public init(config: HarnessConfig, transport: HTTPTransport = URLSessionHTTPTransport()) {
        self.config = config
        self.transport = transport
    }

    public func extract(
        from text: String,
        providerOverride: LLMProvider? = nil,
        modelOverride: String? = nil,
        enableWikiOverride: Bool? = nil,
        database: HarnessDatabase? = nil
    ) throws -> [ExtractedCandidate] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ExtractorError.emptyInput
        }

        let provider = providerOverride ?? config.provider
        let model = modelOverride ?? (providerOverride != nil && providerOverride != config.provider
            ? HarnessConfig.defaultModel(for: provider)
            : config.model)

        let ruleExtractor = RuleBasedExtractor()
        var baseCandidates: [ExtractedCandidate]

        switch provider {
        case .rule:
            baseCandidates = ruleExtractor.extract(from: trimmed)

        case .apple:
            let ruleCandidates = ruleExtractor.extract(from: trimmed)
            let appleCandidates = try AppleFoundationExtractor().extract(from: trimmed)
            baseCandidates = Self.mergeCandidates(ruleCandidates, appleCandidates)

        case .auto:
            let ruleCandidates = ruleExtractor.extract(from: trimmed)
            // FoundationModels is opt-in only (--provider apple). Auto uses configured external LLM API if present, else rule-only.
            if let fallbackProvider = configuredExternalProvider() {
                let llmModel = HarnessConfig.defaultModel(for: fallbackProvider)
                if let llmCandidates = try? extractViaHTTP(provider: fallbackProvider, model: llmModel, text: trimmed) {
                    baseCandidates = Self.mergeCandidates(ruleCandidates, llmCandidates)
                } else {
                    baseCandidates = ruleCandidates
                }
            } else {
                baseCandidates = ruleCandidates
            }

        case .gemini, .ollama, .openai, .anthropic:
            baseCandidates = try extractViaHTTP(provider: provider, model: model, text: trimmed)
        }

        let useWiki = enableWikiOverride ?? config.enableWikipediaLookup
        if useWiki {
            let knownSurfaces = Set(baseCandidates.map { $0.surface.trimmingCharacters(in: .whitespacesAndNewlines) })
            let resolver = WikipediaReadingResolver()
            let queryTerms = resolver.extractQueryTerms(from: trimmed, excluding: knownSurfaces)
            if !queryTerms.isEmpty {
                let wikiCandidates = resolver.resolve(terms: queryTerms, database: database, transport: transport)
                baseCandidates = Self.mergeCandidates(baseCandidates, wikiCandidates)
            }
        }

        return baseCandidates
    }

    private func configuredExternalProvider() -> LLMProvider? {
        if let key = config.geminiAPIKey, !key.isEmpty { return .gemini }
        if let key = config.openAIAPIKey, !key.isEmpty { return .openai }
        if let key = config.anthropicAPIKey, !key.isEmpty { return .anthropic }
        return nil
    }

    private func extractViaHTTP(provider: LLMProvider, model: String, text: String) throws -> [ExtractedCandidate] {
        let request = try buildRequest(provider: provider, model: model, text: text)
        let response = try transport.send(request)

        guard (200..<300).contains(response.statusCode) else {
            let bodyText = String(data: response.body, encoding: .utf8) ?? "<binary>"
            throw ExtractorError.httpError(response.statusCode, bodyText)
        }

        let contentText = try extractAssistantText(provider: provider, data: response.body)
        return try Self.parseCandidatesJSON(from: contentText)
    }

    public static func mergeCandidates(
        _ ruleCandidates: [ExtractedCandidate],
        _ llmCandidates: [ExtractedCandidate]
    ) -> [ExtractedCandidate] {
        var result: [ExtractedCandidate] = []
        var seenPairs = Set<String>()
        var ruleSurfaces = Set<String>()

        for item in ruleCandidates {
            let surface = item.surface.trimmingCharacters(in: .whitespacesAndNewlines)
            let reading = CSVGenerator.normalizeReading(item.reading)
            ruleSurfaces.insert(surface)
            if seenPairs.insert("\(reading)\t\(surface)").inserted {
                result.append(item)
            }
        }

        for item in llmCandidates {
            let surface = item.surface.trimmingCharacters(in: .whitespacesAndNewlines)
            // Rule-based reading for the same surface always wins over LLM guesses.
            guard !ruleSurfaces.contains(surface) else { continue }
            let reading = CSVGenerator.normalizeReading(item.reading)
            if seenPairs.insert("\(reading)\t\(surface)").inserted {
                result.append(item)
            }
        }
        return result
    }

    private func buildRequest(provider: LLMProvider, model: String, text: String) throws -> URLRequest {
        let system = PromptTemplates.systemPrompt
        let user = PromptTemplates.userPrompt(for: text)

        switch provider {
        case .auto, .rule, .apple:
            throw ExtractorError.providerUnavailable("HTTP request is not used for \(provider.rawValue) provider.")
        case .gemini:
            guard let apiKey = config.geminiAPIKey, !apiKey.isEmpty else {
                throw ExtractorError.missingAPIKey("GEMINI_API_KEY")
            }
            guard let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
                  let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent?key=\(encodedKey)") else {
                throw ExtractorError.invalidEndpointURL("Gemini generateContent")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload: [String: Any] = [
                "systemInstruction": [
                    "parts": [["text": system]]
                ],
                "contents": [
                    [
                        "role": "user",
                        "parts": [["text": user]]
                    ]
                ],
                "generationConfig": [
                    "temperature": 0.1
                ]
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            return req
        case .ollama:
            let base = config.ollamaBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let url = URL(string: "\(base)/api/chat") else {
                throw ExtractorError.invalidEndpointURL(base)
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let payload: [String: Any] = [
                "model": model,
                "stream": false,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user]
                ]
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            return req

        case .openai:
            guard let apiKey = config.openAIAPIKey, !apiKey.isEmpty else {
                throw ExtractorError.missingAPIKey("OPENAI_API_KEY")
            }
            guard let url = URL(string: "https://api.openai.com/v1/chat/completions") else {
                throw ExtractorError.invalidEndpointURL("https://api.openai.com/v1/chat/completions")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            let payload: [String: Any] = [
                "model": model,
                "temperature": 0.1,
                "messages": [
                    ["role": "system", "content": system],
                    ["role": "user", "content": user]
                ]
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            return req

        case .anthropic:
            guard let apiKey = config.anthropicAPIKey, !apiKey.isEmpty else {
                throw ExtractorError.missingAPIKey("ANTHROPIC_API_KEY")
            }
            guard let url = URL(string: "https://api.anthropic.com/v1/messages") else {
                throw ExtractorError.invalidEndpointURL("https://api.anthropic.com/v1/messages")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            let payload: [String: Any] = [
                "model": model,
                "max_tokens": 2048,
                "system": system,
                "messages": [
                    ["role": "user", "content": user]
                ]
            ]
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            return req
        }
    }

    private func extractAssistantText(provider: LLMProvider, data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtractorError.invalidResponseFormat("Root JSON is not an object")
        }

        switch provider {
        case .auto, .rule, .apple:
            throw ExtractorError.providerUnavailable("HTTP request is not used for \(provider.rawValue) provider.")
        case .gemini:
            if let candidates = root["candidates"] as? [[String: Any]],
               let first = candidates.first,
               let content = first["content"] as? [String: Any],
               let parts = content["parts"] as? [[String: Any]],
               let text = parts.first?["text"] as? String {
                return text
            }
            throw ExtractorError.invalidResponseFormat("Missing candidates[0].content.parts[0].text in Gemini response")
        case .ollama:
            if let message = root["message"] as? [String: Any],
               let content = message["content"] as? String {
                return content
            }
            throw ExtractorError.invalidResponseFormat("Missing message.content in Ollama response")

        case .openai:
            if let choices = root["choices"] as? [[String: Any]],
               let first = choices.first,
               let message = first["message"] as? [String: Any],
               let content = message["content"] as? String {
                return content
            }
            throw ExtractorError.invalidResponseFormat("Missing choices[0].message.content in OpenAI response")

        case .anthropic:
            if let contentArr = root["content"] as? [[String: Any]],
               let textItem = contentArr.first(where: { ($0["type"] as? String) == "text" }),
               let text = textItem["text"] as? String {
                return text
            }
            throw ExtractorError.invalidResponseFormat("Missing content[].text in Anthropic response")
        }
    }

    public static func parseCandidatesJSON(from rawContent: String) throws -> [ExtractedCandidate] {
        let stripped = stripCodeFences(rawContent)
        guard let startIdx = stripped.firstIndex(of: "["),
              let endIdx = stripped.lastIndex(of: "]"),
              startIdx <= endIdx else {
            throw ExtractorError.invalidResponseFormat("No JSON array found in model output")
        }

        let jsonSlice = String(stripped[startIdx...endIdx])
        guard let data = jsonSlice.data(using: .utf8) else {
            throw ExtractorError.invalidResponseFormat("Invalid UTF-8 in JSON slice")
        }

        do {
            return try JSONDecoder().decode([ExtractedCandidate].self, from: data)
        } catch {
            throw ExtractorError.invalidResponseFormat("JSON decode error: \(error.localizedDescription)")
        }
    }

    private static func stripCodeFences(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("```") {
            if let firstNewline = result.firstIndex(of: "\n") {
                result = String(result[result.index(after: firstNewline)...])
            }
            if let lastFence = result.range(of: "```", options: .backwards) {
                result = String(result[..<lastFence.lowerBound])
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
