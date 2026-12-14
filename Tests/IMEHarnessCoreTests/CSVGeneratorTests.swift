import XCTest
@testable import IMEHarnessCore

final class CSVGeneratorTests: XCTestCase {
    func testNormalizeKatakanaToHiragana() {
        XCTAssertEqual(CSVGenerator.normalizeReading("テストタンゴ"), "てすとたんご")
        XCTAssertEqual(CSVGenerator.normalizeReading("  アンティグラビティー "), "あんてぃぐらびてぃー")
    }

    func testPartOfSpeechNormalization() {
        XCTAssertEqual(PartOfSpeech.normalize("固有名詞"), .commonNoun)
        XCTAssertEqual(PartOfSpeech.normalize("common noun"), .commonNoun)
        XCTAssertEqual(PartOfSpeech.normalize("person name"), .personName)
        XCTAssertEqual(PartOfSpeech.normalize("地名"), .placeName)
        XCTAssertEqual(PartOfSpeech.normalize("unknown_pos"), .commonNoun)
    }

    func testFormatLineAndSmartQuoteEscaping() throws {
        let simple = try CSVGenerator.formatLine(reading: "てすいち", surface: "テスト単語壱", pos: .commonNoun)
        XCTAssertEqual(simple, "てすいち,テスト単語壱,普通名詞")

        let withSpace = try CSVGenerator.formatLine(reading: "えーあい", surface: "AI Agent", pos: .commonNoun)
        XCTAssertEqual(withSpace, "えーあい,“AI Agent”,普通名詞")

        let withComma = try CSVGenerator.formatLine(reading: "かんま", surface: "A,B", pos: .commonNoun)
        XCTAssertEqual(withComma, "かんま,“A,B”,普通名詞")
    }

    func testValidationRejectsInvalidInputs() {
        XCTAssertThrowsError(try CSVGenerator.formatLine(reading: "", surface: "単語", pos: .commonNoun))
        XCTAssertThrowsError(try CSVGenerator.formatLine(reading: "abc", surface: "単語", pos: .commonNoun))
        XCTAssertThrowsError(try CSVGenerator.formatLine(reading: String(repeating: "あ", count: 33), surface: "単語", pos: .commonNoun))
        XCTAssertThrowsError(try CSVGenerator.formatLine(reading: "あ", surface: String(repeating: "漢", count: 65), pos: .commonNoun))
        XCTAssertThrowsError(try CSVGenerator.formatLine(reading: "あ", surface: "行\n改行", pos: .commonNoun))
    }

    func testGenerateSkipsInvalidEntriesAndUsesLF() {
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
        XCTAssertEqual(output.includedCount, 2)
        XCTAssertEqual(output.skippedEntries.count, 1)
        XCTAssertEqual(output.csv, "てすいち,テスト単語壱,普通名詞\nたなか,田中,人名\n")
    }
}
