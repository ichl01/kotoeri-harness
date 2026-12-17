import Foundation
import Testing
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
@testable import IMEHarnessCore

private struct MockLearningDBReader: LearningDBReader {
    let entries: [LearnedEntry]

    func readLearnedEntries() throws -> [LearnedEntry] {
        entries
    }
}

private final class DummyReconcileBackend: DictionarySyncBackend, @unchecked Sendable {
    var syncedSurfaces: [String] = []

    func sync(entries: [DictionaryEntry], dryRun: Bool, restartIME: Bool) throws -> SyncResult {
        if !dryRun {
            syncedSurfaces = entries.map(\.surface)
        }
        return SyncResult(
            route: .specialty,
            entryCount: entries.count,
            skippedCount: 0,
            dryRun: dryRun,
            replacedExisting: true,
            restartedIME: false,
            outputPath: nil,
            csvPreview: nil,
            message: "Synced \(entries.count) entries."
        )
    }

    func uninstall() throws -> String { "ok" }
    func diagnose() -> DiagnosticReport { DiagnosticReport(checks: []) }
}

@Suite("LearningDBReconciler")
struct LearningDBReconcilerTests {
    @Test("Reconcile promotes matched trials, rejects conflicts and expired trials")
    func reconcilePromotesAndRejectsTrials() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let pastDate = HarnessDatabase.isoTimestamp(Date().addingTimeInterval(-3600))
        let futureDate = HarnessDatabase.isoTimestamp(Date().addingTimeInterval(7 * 86_400))

        // 1. Matched in learning DB -> promoted to approved
        let e1 = try db.upsertEntry(
            reading: "てすいち",
            surface: "テスト単語壱",
            status: .trial,
            expiresAt: futureDate
        )
        // 2. Conflicted (same reading, different surface in learning DB) -> rejected
        let e2 = try db.upsertEntry(
            reading: "こうせい",
            surface: "構成案",
            status: .trial,
            expiresAt: futureDate
        )
        // 3. Expired TTL -> rejected
        let e3 = try db.upsertEntry(
            reading: "きげんぎれ",
            surface: "期限切れ語",
            status: .trial,
            expiresAt: pastDate
        )
        // 4. Still active and unlearned -> stays trial
        let e4 = try db.upsertEntry(
            reading: "まだつかってない",
            surface: "未確定語",
            status: .trial,
            expiresAt: futureDate
        )

        let reader = MockLearningDBReader(entries: [
            LearnedEntry(reading: "てすいち", surface: "テスト単語壱"),
            LearnedEntry(reading: "こうせい", surface: "校正")
        ])
        let reconciler = LearningDBReconciler(reader: reader)
        let result = try reconciler.reconcile(database: db, ttlDays: 14)

        #expect(result.promotedIDs == [e1.id])
        #expect(result.rejectedConflictedIDs == [e2.id])
        #expect(result.rejectedExpiredIDs == [e3.id])
        #expect(result.remainingTrialCount == 1)

        #expect(try db.getEntry(id: e1.id).status == .approved)
        #expect(try db.getEntry(id: e2.id).status == .rejected)
        #expect(try db.getEntry(id: e3.id).status == .rejected)
        #expect(try db.getEntry(id: e4.id).status == .trial)
    }

    @Test("SQLiteLearningDBReader decodes UTF-16LE BLOBs read-only")
    func sqliteLearningDBReaderDecodesUTF16LE() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kotoeri-harness-reconcile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("DynamicPhraseLexicon_ja_JP.db").path
        var handle: OpaquePointer?
        #expect(sqlite3_open(dbPath, &handle) == SQLITE_OK)
        defer { if let handle { sqlite3_close(handle) } }

        #expect(sqlite3_exec(handle, "CREATE TABLE Words (Identifier INTEGER PRIMARY KEY, Reading BLOB, Surface BLOB);", nil, nil, nil) == SQLITE_OK)

        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(handle, "INSERT INTO Words (Identifier, Reading, Surface) VALUES (1, ?, ?);", -1, &stmt, nil) == SQLITE_OK)
        let readingData = "てすいち".data(using: .utf16LittleEndian)!
        let surfaceData = "テスト単語壱".data(using: .utf16LittleEndian)!
        let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = readingData.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 1, ptr.baseAddress, Int32(readingData.count), sqliteTransient)
        }
        _ = surfaceData.withUnsafeBytes { ptr in
            sqlite3_bind_blob(stmt, 2, ptr.baseAddress, Int32(surfaceData.count), sqliteTransient)
        }
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
        sqlite3_finalize(stmt)

        let reader = SQLiteLearningDBReader(dbPath: dbPath)
        let items = try reader.readLearnedEntries()
        #expect(items == [LearnedEntry(reading: "てすいち", surface: "テスト単語壱")])
    }

    @Test("CLI reconcile command updates trials and syncs")
    func cliReconcileAndSync() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let backend = DummyReconcileBackend()
        let futureDate = HarnessDatabase.isoTimestamp(Date().addingTimeInterval(7 * 86_400))
        let pastDate = HarnessDatabase.isoTimestamp(Date().addingTimeInterval(-3600))

        _ = try db.upsertEntry(reading: "てすいち", surface: "テスト単語壱", status: .trial, expiresAt: futureDate)
        _ = try db.upsertEntry(reading: "きげんぎれ", surface: "期限切れ語", status: .trial, expiresAt: pastDate)

        let reader = MockLearningDBReader(entries: [
            LearnedEntry(reading: "てすいち", surface: "テスト単語壱")
        ])
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .auto,
            model: "auto",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        let app = CLIApp(
            database: db,
            backend: backend,
            learningDBReader: reader,
            config: config
        )

        let out = app.run(arguments: ["kotoeri-harness", "reconcile", "--sync"])
        #expect(out.exitCode == 0)
        #expect(out.stdout.contains("promoted=1"))
        #expect(out.stdout.contains("rejected_expired=1"))
        #expect(backend.syncedSurfaces == ["テスト単語壱"])
    }
}
