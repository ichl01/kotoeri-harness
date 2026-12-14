import Foundation
import Testing
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
@testable import IMEHarnessCore

private final class Phase3DummyBackend: DictionarySyncBackend, @unchecked Sendable {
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

@Suite("Phase 3 Retype and Learning Inspector")
struct Phase3Tests {
    @Test("RetypeDetector detects correction after backspace within time window")
    func retypeDetectorDetectsCorrection() {
        let detector = RetypeDetector()
        let t0 = Date(timeIntervalSince1970: 1_000)

        #expect(detector.recordSnapshot("今日は", at: t0) == nil)
        #expect(detector.recordSnapshot("今日はて水中", at: t0.addingTimeInterval(0.5)) == nil)
        detector.recordBackspace(at: t0.addingTimeInterval(1.0))
        #expect(detector.recordSnapshot("今日は", at: t0.addingTimeInterval(1.5)) == nil)

        let event = detector.recordSnapshot("今日はテスト単語壱", at: t0.addingTimeInterval(2.5))
        #expect(event?.before == "て水中")
        #expect(event?.after == "テスト単語壱")
    }

    @Test("RomajiConverter converts common Japanese romaji patterns")
    func romajiConverterPatterns() {
        #expect(RomajiConverter.toHiragana("souhousai") == "そうほうさい")
        #expect(RomajiConverter.toHiragana("tsukubadaigaku") == "つくばだいがく")
        #expect(RomajiConverter.toHiragana("kottoeri") == "こっとえり")
        #expect(RomajiConverter.toHiragana("anthigurabithi") == "あんてぃぐらびてぃ")
        #expect(RomajiConverter.toHiragana("nyuuryoku") == "にゅうりょく")
        #expect(RomajiConverter.toHiragana("n'a") == "んあ")
        #expect(RomajiConverter.toHiragana("chotto") == "ちょっと")
        #expect(RomajiConverter.toHiragana("kyu-") == "きゅー")
        #expect(RomajiConverter.toHiragana("incomplete_k") == nil)
        #expect(RomajiConverter.toHiragana("") == nil)
    }

    @Test("RetypeDetector infers hiragana reading from romaji keystrokes")
    func retypeDetectorInfersRomajiReading() {
        let detector = RetypeDetector()
        let t0 = Date(timeIntervalSince1970: 1_500)

        #expect(detector.recordSnapshot("今日は", at: t0) == nil)
        #expect(detector.recordSnapshot("今日はて水中", at: t0.addingTimeInterval(0.5)) == nil)
        detector.recordBackspace(at: t0.addingTimeInterval(1.0))
        #expect(detector.recordSnapshot("今日は", at: t0.addingTimeInterval(1.5)) == nil)

        for ch in "tesuichix" {
            detector.recordTypedCharacter(ch, at: t0.addingTimeInterval(1.8))
        }
        // Simulate backspace fixing typo 'x'
        detector.recordBackspace(at: t0.addingTimeInterval(1.9))

        let event = detector.recordSnapshot("今日はテスト単語壱", at: t0.addingTimeInterval(2.5))
        #expect(event?.before == "て水中")
        #expect(event?.after == "テスト単語壱")
        #expect(event?.inferredReading == "てすいち")
    }

    @Test("RetypeDetector ignores deletions after timeout or identical retypes")
    func retypeDetectorTimeoutsAndSameText() {
        let detector = RetypeDetector()
        let t0 = Date(timeIntervalSince1970: 2_000)

        #expect(detector.recordSnapshot("テスト", at: t0) == nil)
        // Backspace too late (> 5s)
        detector.recordBackspace(at: t0.addingTimeInterval(6.0))
        #expect(detector.recordSnapshot("", at: t0.addingTimeInterval(6.5)) == nil)
        #expect(detector.recordSnapshot("別の語", at: t0.addingTimeInterval(7.0)) == nil)

        // Identical text retyped
        let t1 = t0.addingTimeInterval(20.0)
        #expect(detector.recordSnapshot("固定語", at: t1) == nil)
        detector.recordBackspace(at: t1.addingTimeInterval(1.0))
        #expect(detector.recordSnapshot("", at: t1.addingTimeInterval(1.5)) == nil)
        #expect(detector.recordSnapshot("固定語", at: t1.addingTimeInterval(2.0)) == nil)
    }

    @Test("LearningDBInspector summarizes databases, detects conflicts, and lists recent entries")
    func learningDBInspectorReadsUTF16LE() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kotoeri-inspect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let phraseDB = tempDir.appendingPathComponent("DynamicPhraseLexicon_ja_JP.db").path
        var handle: OpaquePointer?
        #expect(sqlite3_open(phraseDB, &handle) == SQLITE_OK)
        defer { if let handle { sqlite3_close(handle) } }

        #expect(sqlite3_exec(handle, """
        CREATE TABLE Assist (Identifier INTEGER PRIMARY KEY, LastSeedValue INTEGER, LastUpdateTime REAL, Version INTEGER DEFAULT 2);
        INSERT INTO Assist (Identifier, LastSeedValue, LastUpdateTime, Version) VALUES (1, 102, 0.0, 2);
        CREATE TABLE Words (Identifier INTEGER PRIMARY KEY, Seed INTEGER, Reading BLOB, Surface BLOB);
        """, nil, nil, nil) == SQLITE_OK)

        let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let rows: [(Int64, Int64, String, String)] = [
            (1, 100, "てすいち", "テスト単語壱"),
            (2, 101, "こうせい", "構成"),
            (3, 102, "こうせい", "校正")
        ]
        for (id, seed, reading, surface) in rows {
            var stmt: OpaquePointer?
            #expect(sqlite3_prepare_v2(handle, "INSERT INTO Words (Identifier, Seed, Reading, Surface) VALUES (?, ?, ?, ?);", -1, &stmt, nil) == SQLITE_OK)
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_bind_int64(stmt, 2, seed)
            let rData = reading.data(using: .utf16LittleEndian)!
            let sData = surface.data(using: .utf16LittleEndian)!
            _ = rData.withUnsafeBytes { sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32(rData.count), sqliteTransient) }
            _ = sData.withUnsafeBytes { sqlite3_bind_blob(stmt, 4, $0.baseAddress, Int32(sData.count), sqliteTransient) }
            #expect(sqlite3_step(stmt) == SQLITE_DONE)
            sqlite3_finalize(stmt)
        }

        let inspector = LearningDBInspector(directory: tempDir.path)
        let report = try inspector.inspect(recentLimit: 2)

        #expect(report.databases.count == 5)
        let phraseSummary = report.databases.first { $0.name == "DynamicPhraseLexicon_ja_JP.db" }
        #expect(phraseSummary?.exists == true)
        #expect(phraseSummary?.wordCount == 3)
        #expect(phraseSummary?.lastSeedValue == 102)

        #expect(report.conflicts.count == 1)
        #expect(report.conflicts[0].reading == "こうせい")
        #expect(report.conflicts[0].surfaces == ["構成", "校正"])

        #expect(report.recentEntries.count == 2)
        #expect(report.recentEntries[0].surface == "校正")
        #expect(report.recentEntries[1].surface == "構成")

        // Verify CLI inspect-learning --json
        let db = try HarnessDatabase(path: ":memory:")
        let config = HarnessConfig(databasePath: ":memory:", provider: .auto, model: "auto", ollamaBaseURL: "http://127.0.0.1:11434")
        let app = CLIApp(database: db, backend: Phase3DummyBackend(), config: config)
        let out = app.run(arguments: ["kotoeri-harness", "inspect-learning", "--dir", tempDir.path, "--recent", "2", "--json"])
        #expect(out.exitCode == 0)
        #expect(out.stdout.contains("\"wordCount\" : 3"))
    }
}
