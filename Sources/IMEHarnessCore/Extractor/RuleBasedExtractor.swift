import Foundation

public struct RuleBasedExtractor: Sendable {
    public init() {}

    public func extract(from rawText: String) -> [ExtractedCandidate] {
        let cleaned = stripNoise(from: rawText)
        guard !cleaned.isEmpty else { return [] }

        var candidates: [ExtractedCandidate] = []
        var seenKeys = Set<String>()

        func appendUnique(_ candidate: ExtractedCandidate) {
            let normalizedReading = CSVGenerator.normalizeReading(candidate.reading)
            let trimmedSurface = candidate.surface.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !normalizedReading.isEmpty, !trimmedSurface.isEmpty else { return }
            guard (try? CSVGenerator.validateReading(normalizedReading)) != nil,
                  (try? CSVGenerator.validateSurface(trimmedSurface)) != nil else {
                return
            }
            let key = "\(normalizedReading)\t\(trimmedSurface)"
            guard seenKeys.insert(key).inserted else { return }
            candidates.append(ExtractedCandidate(
                reading: normalizedReading,
                surface: trimmedSurface,
                pos: candidate.pos,
                confidence: candidate.confidence
            ))
        }

        // 1. Ruby-annotated terms: e.g. 筑波大学（つくばだいがく）, Antigravity(あんてぃぐらびてぃ)
        for match in matches(pattern: #"([一-龥々ヶA-Za-z0-9ー・]{2,30})[（(]([ぁ-んァ-ヶー]{2,32})[）)]"#, in: cleaned) {
            if let surface = group(match, at: 1, in: cleaned),
               let reading = group(match, at: 2, in: cleaned) {
                appendUnique(ExtractedCandidate(
                    reading: reading,
                    surface: surface,
                    pos: PartOfSpeech.commonNoun.rawValue,
                    confidence: 0.95
                ))
            }
        }

        // 2. Katakana compound terms (4..24 chars, optionally containing '・')
        for match in matches(pattern: #"[ァ-ヶー]{2,}(?:・[ァ-ヶー]+)*"#, in: cleaned) {
            if let surface = group(match, at: 0, in: cleaned) {
                let charCount = surface.count
                guard charCount >= 4 && charCount <= 24 else { continue }
                let readingSource = surface.replacingOccurrences(of: "・", with: "")
                appendUnique(ExtractedCandidate(
                    reading: readingSource,
                    surface: surface,
                    pos: PartOfSpeech.commonNoun.rawValue,
                    confidence: 0.75
                ))
            }
        }

        // 3. macOS-only single short phrase reading inference via CFStringTokenizer
        #if os(macOS)
        let singleLine = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if !singleLine.contains("\n"),
           !singleLine.contains("。"),
           !singleLine.contains("、"),
           singleLine.count >= 2 && singleLine.count <= 20,
           containsKanji(singleLine),
           let inferred = inferReadingWithCFTokenizer(singleLine) {
            appendUnique(ExtractedCandidate(
                reading: inferred,
                surface: singleLine,
                pos: PartOfSpeech.commonNoun.rawValue,
                confidence: 0.70
            ))
        }
        #endif

        return candidates
    }

    public func stripNoise(from text: String) -> String {
        var result = text
        // Remove fenced code blocks
        result = replacingRegex(#"```[\s\S]*?```"#, in: result, with: " ")
        // Remove URLs
        result = replacingRegex(#"https?://[^\s)\]>」』]+"#, in: result, with: " ")
        // Remove email addresses
        result = replacingRegex(#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, in: result, with: " ")
        // Remove 16+ char alphanumeric hashes/tokens
        result = replacingRegex(#"\b[A-Za-z0-9_-]{16,}\b"#, in: result, with: " ")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func replacingRegex(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return text
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }

    private func matches(pattern: String, in text: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range)
    }

    private func group(_ match: NSTextCheckingResult, at index: Int, in text: String) -> String? {
        let nsRange = match.range(at: index)
        guard nsRange.location != NSNotFound, let range = Range(nsRange, in: text) else {
            return nil
        }
        return String(text[range])
    }

    #if os(macOS)
    private func containsKanji(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF) || scalar.value == 0x3005
        }
    }

    private func inferReadingWithCFTokenizer(_ text: String) -> String? {
        let range = CFRangeMake(0, text.utf16.count)
        let locale = Locale(identifier: "ja_JP") as CFLocale
        guard let tokenizer = CFStringTokenizerCreate(
            kCFAllocatorDefault,
            text as CFString,
            range,
            kCFStringTokenizerUnitWordBoundary,
            locale
        ) else {
            return nil
        }

        var output = ""
        while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
            if let latinRef = CFStringTokenizerCopyCurrentTokenAttribute(
                tokenizer,
                kCFStringTokenizerAttributeLatinTranscription
            ) as? String {
                let mutable = NSMutableString(string: latinRef)
                CFStringTransform(mutable, nil, kCFStringTransformLatinHiragana, false)
                output.append(mutable as String)
            } else {
                let currentRange = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                if currentRange.location != kCFNotFound,
                   let swiftRange = Range(NSRange(location: currentRange.location, length: currentRange.length), in: text) {
                    output.append(String(text[swiftRange]))
                }
            }
        }
        let normalized = CSVGenerator.normalizeReading(output)
        return normalized.isEmpty ? nil : normalized
    }
    #endif
}
