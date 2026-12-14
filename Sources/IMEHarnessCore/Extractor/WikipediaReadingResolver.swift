import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct WikipediaReadingResolver: Sendable {
    public init() {}

    public func extractQueryTerms(
        from rawText: String,
        excluding knownSurfaces: Set<String> = [],
        limit: Int = 10
    ) -> [String] {
        let cleaned = RuleBasedExtractor().stripNoise(from: rawText)
        guard !cleaned.isEmpty, limit > 0 else { return [] }

        var terms: [String] = []
        var seen = Set<String>()

        func addIfEligible(_ term: String) {
            guard terms.count < limit else { return }
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !knownSurfaces.contains(trimmed),
                  seen.insert(trimmed).inserted else {
                return
            }
            terms.append(trimmed)
        }

        // 1. Kanji compounds (2..12 chars)
        for item in regexMatches(#"[一-龥々ヶ]{2,12}"#, in: cleaned) {
            addIfEligible(item)
        }

        // 2. Capitalized ASCII technical/proper terms (3..24 chars)
        for item in regexMatches(#"\b[A-Z][A-Za-z0-9.+-]{2,23}\b"#, in: cleaned) {
            addIfEligible(item)
        }

        return terms
    }

    public func resolve(
        terms: [String],
        database: HarnessDatabase? = nil,
        transport: HTTPTransport = URLSessionHTTPTransport()
    ) -> [ExtractedCandidate] {
        var resolved: [ExtractedCandidate] = []

        for term in terms {
            if let database, let cached = try? database.lookupWikiCache(surface: term), cached.cached {
                if let reading = cached.reading,
                   (try? CSVGenerator.validateReading(reading)) != nil {
                    resolved.append(ExtractedCandidate(
                        reading: reading,
                        surface: term,
                        pos: PartOfSpeech.commonNoun.rawValue,
                        confidence: 0.85
                    ))
                }
                continue
            }

            let reading = fetchReadingFromWikipedia(term: term, transport: transport)
            if let database {
                try? database.saveWikiCache(surface: term, reading: reading)
            }
            if let reading {
                resolved.append(ExtractedCandidate(
                    reading: reading,
                    surface: term,
                    pos: PartOfSpeech.commonNoun.rawValue,
                    confidence: 0.85
                ))
            }
        }

        return resolved
    }

    private func fetchReadingFromWikipedia(term: String, transport: HTTPTransport) -> String? {
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://ja.wikipedia.org/api/rest_v1/page/summary/\(encoded)") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("ime-harness/\(CLIApp.version)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let response = try? transport.send(request),
              response.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let extract = root["extract"] as? String else {
            return nil
        }

        return parseReadingFromSummaryExtract(extract)
    }

    public func parseReadingFromSummaryExtract(_ extract: String) -> String? {
        // Match the first parenthesized reading near the start of a Wikipedia summary, e.g.:
        // "雙峰祭（そうほうさい）は..." or "Kubernetes（クーバネティス、英語: ...）は..."
        guard let regex = try? NSRegularExpression(pattern: #"[（(]\s*([ぁ-んァ-ヶー]{2,32})"#),
              let match = regex.firstMatch(
                  in: extract,
                  options: [],
                  range: NSRange(extract.startIndex..<extract.endIndex, in: extract)
              ),
              let range = Range(match.range(at: 1), in: extract) else {
            return nil
        }

        let candidateReading = CSVGenerator.normalizeReading(String(extract[range]))
        return try? CSVGenerator.validateReading(candidateReading)
    }

    private func regexMatches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            guard let swiftRange = Range(match.range(at: 0), in: text) else { return nil }
            return String(text[swiftRange])
        }
    }
}
