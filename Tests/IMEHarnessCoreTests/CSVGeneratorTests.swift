import Testing
@testable import IMEHarnessCore

@Suite("CSVGenerator")
struct CSVGeneratorTests {
    @Test("Normalize Katakana readings to Hiragana")
    func normalizeKatakanaToHiragana() {
        #expect(CSVGenerator.normalizeReading("テストタンゴ") == "てすとたんご")
        #expect(CSVGenerator.normalizeReading("  アンティグラビティー ") == "あんてぃぐらびてぃー")
    }

    @Test("Normalize part of speech tags")
    func partOfSpeechNormalization() {
        #expect(PartOfSpeech.normalize("固有名詞") == .commonNoun)
        #expect(PartOfSpeech.normalize("common noun") == .commonNoun)
        #expect(PartOfSpeech.normalize("person name") == .personName)
        #expect(PartOfSpeech.normalize("地名") == .placeName)
        #expect(PartOfSpeech.normalize("unknown_pos") == .commonNoun)
    }

    @Test("Format CSV line with smart quotes when needed")
    func formatLineAndSmartQuoteEscaping() throws {
        let simple = try CSVGenerator.formatLine(reading: "てすいち", surface: "テスト単語壱", pos: .commonNoun)
        #expect(simple == "てすいち,テスト単語壱,普通名詞")

        let withSpace = try CSVGenerator.formatLine(reading: "えーあい", surface: "AI Agent", pos: .commonNoun)
        #expect(withSpace == "えーあい,“AI Agent”,普通名詞")

        let withComma = try CSVGenerator.formatLine(reading: "かんま", surface: "A,B", pos: .commonNoun)
        #expect(withComma == "かんま,“A,B”,普通名詞")
    }

    @Test("Reject invalid readings and surfaces")
    func validationRejectsInvalidInputs() {
        #expect(throws: CSVValidationError.self) {
            try CSVGenerator.formatLine(reading: "", surface: "単語", pos: .commonNoun)
        }
        #expect(throws: CSVValidationError.self) {
            try CSVGenerator.formatLine(reading: "abc", surface: "単語", pos: .commonNoun)
        }
        #expect(throws: CSVValidationError.self) {
            try CSVGenerator.formatLine(reading: String(repeating: "あ", count: 33), surface: "単語", pos: .commonNoun)
        }
        #expect(throws: CSVValidationError.self) {
            try CSVGenerator.formatLine(reading: "あ", surface: String(repeating: "漢", count: 65), pos: .commonNoun)
        }
        #expect(throws: CSVValidationError.self) {
            try CSVGenerator.formatLine(reading: "あ", surface: "行\n改行", pos: .commonNoun)
        }
    }

    @Test("Generate LF CSV and skip invalid entries")
    func generateSkipsInvalidEntriesAndUsesLF() {
        let now = "2026-12-13T00:00:00Z"
        let entries = [
            DictionaryEntry(
                id: 1, reading: "てすいち", surface: "テスト単語壱", pos: .commonNoun,
                route: .specialty, status: .approved, confidence: 1.0, hitCount: 1,
                expiresAt: nil, sourceKind: .manual, sourceDetail: nil, createdAt: now, updatedAt: now
            ),
            DictionaryEntry(
                id: 2, reading: "invalid_romaji", surface: "無効", pos: .commonNoun,
                route: .specialty, status: .approved, confidence: 1.0, hitCount: 1,
                expiresAt: nil, sourceKind: .manual, sourceDetail: nil, createdAt: now, updatedAt: now
            ),
            DictionaryEntry(
                id: 3, reading: "たなか", surface: "田中", pos: .personName,
                route: .specialty, status: .approved, confidence: 1.0, hitCount: 1,
                expiresAt: nil, sourceKind: .manual, sourceDetail: nil, createdAt: now, updatedAt: now
            )
        ]

        let output = CSVGenerator.generate(from: entries)
        #expect(output.includedCount == 2)
        #expect(output.skippedEntries.count == 1)
        #expect(output.csv == "てすいち,テスト単語壱,普通名詞\nたなか,田中,人名\n")
    }
}
