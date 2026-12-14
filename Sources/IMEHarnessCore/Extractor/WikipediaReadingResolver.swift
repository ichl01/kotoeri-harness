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

        // 2. Capitalized ASCII technical/proper terms (3..24 chars) even when adjacent to Japanese particles
        for item in regexMatches(#"(?<![A-Za-z0-9])[A-Z][A-Za-z0-9.+-]{2,23}(?![A-Za-z0-9])"#, in: cleaned) {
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
        let rest = fetchRestSummaryExtract(term: term, transport: transport)
        if let summaryExtract = rest.extract,
           let reading = parseReadingFromSummaryExtract(summaryExtract) {
            return reading
        }
        // Only fall back to Action API if the page exists (200) but REST summary omitted parenthesized reading.
        if rest.statusCode == 200,
           let actionExtract = fetchActionAPIExtract(term: term, transport: transport),
           let reading = parseReadingFromSummaryExtract(actionExtract) {
            return reading
        }
        return nil
    }

    private func fetchRestSummaryExtract(term: String, transport: HTTPTransport) -> (statusCode: Int, extract: String?) {
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://ja.wikipedia.org/api/rest_v1/page/summary/\(encoded)") else {
            return (0, nil)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("kotoeri-harness/\(CLIApp.version)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let response = try? transport.send(request) else {
            return (0, nil)
        }
        guard response.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let extract = root["extract"] as? String else {
            return (response.statusCode, nil)
        }
        return (response.statusCode, extract)
    }

    private func fetchActionAPIExtract(term: String, transport: HTTPTransport) -> String? {
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://ja.wikipedia.org/w/api.php?action=query&prop=extracts&exintro=1&explaintext=1&exsentences=1&redirects=1&format=json&titles=\(encoded)") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("kotoeri-harness/\(CLIApp.version)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let response = try? transport.send(request),
              response.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
              let query = root["query"] as? [String: Any],
              let pages = query["pages"] as? [String: Any] else {
            return nil
        }

        for case let page as [String: Any] in pages.values {
            if let extract = page["extract"] as? String, !extract.isEmpty {
                return extract
            }
        }
        return nil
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
