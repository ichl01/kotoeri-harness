import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum HarnessDatabaseError: Error, LocalizedError, Equatable {
    case openFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case entryNotFound(Int64)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): return "SQLite prepare failed: \(msg)"
        case .stepFailed(let msg): return "SQLite step failed: \(msg)"
        case .entryNotFound(let id): return "Entry not found: \(id)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class HarnessDatabase {
    private var db: OpaquePointer?

    public init(path: String) throws {
        if path != ":memory:" {
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            } catch {
                throw HarnessDatabaseError.openFailed(
                    "Cannot create database directory for '\(path)': \(error.localizedDescription)"
                )
            }
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let handle { sqlite3_close(handle) }
            throw HarnessDatabaseError.openFailed("'\(path)': \(msg)")
        }
        self.db = opened
        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA foreign_keys = ON;")
        try migrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    private func migrate() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS entries (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            reading TEXT NOT NULL,
            surface TEXT NOT NULL,
            pos TEXT NOT NULL DEFAULT '普通名詞',
            route TEXT NOT NULL DEFAULT 'specialty',
            status TEXT NOT NULL DEFAULT 'pending',
            confidence REAL,
            hit_count INTEGER NOT NULL DEFAULT 1,
            expires_at TEXT,
            source_kind TEXT,
            source_detail TEXT,
            created_at TEXT NOT NULL,
            updated_at TEXT NOT NULL,
            UNIQUE(reading, surface, route)
        );
        """)

        try execute("""
        CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            source_kind TEXT NOT NULL,
            content_hash TEXT NOT NULL UNIQUE,
            raw_text TEXT NOT NULL,
            processed INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL
        );
        """)

        try execute("""
        CREATE TABLE IF NOT EXISTS sync_history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            route TEXT NOT NULL,
            entry_count INTEGER NOT NULL,
            success INTEGER NOT NULL,
            message TEXT NOT NULL,
            created_at TEXT NOT NULL
        );
        """)

        try execute("""
        CREATE TABLE IF NOT EXISTS wiki_cache (
            surface TEXT PRIMARY KEY,
            reading TEXT,
            checked_at TEXT NOT NULL
        );
        """)
    }

    @discardableResult
    public func upsertEntry(
        reading: String,
        surface: String,
        pos: PartOfSpeech = .commonNoun,
        route: SyncRoute = .specialty,
        status: EntryStatus = .pending,
        confidence: Double? = nil,
        expiresAt: String? = nil,
        sourceKind: SourceKind? = .manual,
        sourceDetail: String? = nil
    ) throws -> DictionaryEntry {
        let now = Self.isoTimestamp()
        let normalizedReading = CSVGenerator.normalizeReading(reading)
        let trimmedSurface = surface.trimmingCharacters(in: .whitespacesAndNewlines)

        let existingID = try findEntryID(reading: normalizedReading, surface: trimmedSurface, route: route)
        if let existingID {
            let sql = """
            UPDATE entries
            SET pos = ?,
                hit_count = hit_count + 1,
                confidence = COALESCE(?, confidence),
                expires_at = COALESCE(?, expires_at),
                source_kind = COALESCE(?, source_kind),
                source_detail = COALESCE(?, source_detail),
                status = CASE
                    WHEN ? = 'approved' THEN 'approved'
                    WHEN ? = 'synced' THEN 'synced'
                    ELSE status
                END,
                updated_at = ?
            WHERE id = ?;
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, pos.rawValue)
            bindOptionalDouble(stmt, 2, confidence)
            bindOptionalText(stmt, 3, expiresAt)
            bindOptionalText(stmt, 4, sourceKind?.rawValue)
            bindOptionalText(stmt, 5, sourceDetail)
            bindText(stmt, 6, status.rawValue)
            bindText(stmt, 7, status.rawValue)
            bindText(stmt, 8, now)
            sqlite3_bind_int64(stmt, 9, existingID)
            try stepDone(stmt)
            return try getEntry(id: existingID)
        } else {
            let sql = """
            INSERT INTO entries (
                reading, surface, pos, route, status, confidence, hit_count,
                expires_at, source_kind, source_detail, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?, ?);
            """
            let stmt = try prepare(sql)
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, normalizedReading)
            bindText(stmt, 2, trimmedSurface)
            bindText(stmt, 3, pos.rawValue)
            bindText(stmt, 4, route.rawValue)
            bindText(stmt, 5, status.rawValue)
            bindOptionalDouble(stmt, 6, confidence)
            bindOptionalText(stmt, 7, expiresAt)
            bindOptionalText(stmt, 8, sourceKind?.rawValue)
            bindOptionalText(stmt, 9, sourceDetail)
            bindText(stmt, 10, now)
            bindText(stmt, 11, now)
            try stepDone(stmt)
            let insertedID = sqlite3_last_insert_rowid(db)
            return try getEntry(id: insertedID)
        }
    }

    public func getEntry(id: Int64) throws -> DictionaryEntry {
        let sql = """
        SELECT id, reading, surface, pos, route, status, confidence, hit_count,
               expires_at, source_kind, source_detail, created_at, updated_at
        FROM entries WHERE id = ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return readEntry(stmt)
        }
        throw HarnessDatabaseError.entryNotFound(id)
    }

    public func listEntries(
        status: EntryStatus? = nil,
        route: SyncRoute? = nil
    ) throws -> [DictionaryEntry] {
        var clauses: [String] = []
        if status != nil { clauses.append("status = ?") }
        if route != nil { clauses.append("route = ?") }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
        SELECT id, reading, surface, pos, route, status, confidence, hit_count,
               expires_at, source_kind, source_detail, created_at, updated_at
        FROM entries
        \(whereClause)
        ORDER BY id ASC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }

        var idx: Int32 = 1
        if let status {
            bindText(stmt, idx, status.rawValue)
            idx += 1
        }
        if let route {
            bindText(stmt, idx, route.rawValue)
        }

        var result: [DictionaryEntry] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                result.append(readEntry(stmt))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw HarnessDatabaseError.stepFailed(lastErrorMessage())
            }
        }
        return result
    }

    public func listSyncableEntries(route: SyncRoute = .specialty) throws -> [DictionaryEntry] {
        let sql = """
        SELECT id, reading, surface, pos, route, status, confidence, hit_count,
               expires_at, source_kind, source_detail, created_at, updated_at
        FROM entries
        WHERE route = ? AND status IN ('trial', 'approved', 'synced')
        ORDER BY id ASC;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, route.rawValue)

        var result: [DictionaryEntry] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                result.append(readEntry(stmt))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw HarnessDatabaseError.stepFailed(lastErrorMessage())
            }
        }
        return result
    }

    @discardableResult
    public func updateEntryStatus(id: Int64, status: EntryStatus) throws -> DictionaryEntry {
        let now = Self.isoTimestamp()
        let sql = "UPDATE entries SET status = ?, updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, status.rawValue)
        bindText(stmt, 2, now)
        sqlite3_bind_int64(stmt, 3, id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw HarnessDatabaseError.entryNotFound(id)
        }
        return try getEntry(id: id)
    }

    @discardableResult
    public func approveEntry(id: Int64) throws -> DictionaryEntry {
        let now = Self.isoTimestamp()
        let sql = "UPDATE entries SET status = 'approved', updated_at = ? WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, now)
        sqlite3_bind_int64(stmt, 2, id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw HarnessDatabaseError.entryNotFound(id)
        }
        return try getEntry(id: id)
    }

    @discardableResult
    public func approveAllPending() throws -> Int {
        let now = Self.isoTimestamp()
        let sql = "UPDATE entries SET status = 'approved', updated_at = ? WHERE status = 'pending';"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, now)
        try stepDone(stmt)
        return Int(sqlite3_changes(db))
    }

    public func removeEntry(id: Int64) throws {
        let sql = "DELETE FROM entries WHERE id = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, id)
        try stepDone(stmt)
        if sqlite3_changes(db) == 0 {
            throw HarnessDatabaseError.entryNotFound(id)
        }
    }

    public func markEntriesSynced(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        let now = Self.isoTimestamp()
        let placeholders = ids.map { _ in "?" }.joined(separator: ", ")
        let sql = "UPDATE entries SET status = 'synced', updated_at = ? WHERE id IN (\(placeholders));"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, now)
        for (index, id) in ids.enumerated() {
            sqlite3_bind_int64(stmt, Int32(index + 2), id)
        }
        try stepDone(stmt)
    }

    public func countsByStatus() throws -> [EntryStatus: Int] {
        let sql = "SELECT status, COUNT(*) FROM entries GROUP BY status;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        var counts: [EntryStatus: Int] = [:]
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                if let raw = columnText(stmt, 0), let status = EntryStatus(rawValue: raw) {
                    counts[status] = Int(sqlite3_column_int64(stmt, 1))
                }
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw HarnessDatabaseError.stepFailed(lastErrorMessage())
            }
        }
        return counts
    }

    @discardableResult
    public func recordEventIfNew(
        sourceKind: SourceKind,
        rawText: String,
        processed: Bool = false
    ) throws -> (inserted: Bool, hash: String) {
        let hash = Self.sha256Hex(rawText)
        let now = Self.isoTimestamp()
        let sql = """
        INSERT OR IGNORE INTO events (source_kind, content_hash, raw_text, processed, created_at)
        VALUES (?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceKind.rawValue)
        bindText(stmt, 2, hash)
        bindText(stmt, 3, rawText)
        sqlite3_bind_int(stmt, 4, processed ? 1 : 0)
        bindText(stmt, 5, now)
        try stepDone(stmt)
        return (sqlite3_changes(db) > 0, hash)
    }

    public func markEventProcessed(hash: String) throws {
        let sql = "UPDATE events SET processed = 1 WHERE content_hash = ?;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, hash)
        try stepDone(stmt)
    }

    public func listUnprocessedEvents(limit: Int = 50) throws -> [IngestEvent] {
        let sql = """
        SELECT id, source_kind, content_hash, raw_text, processed, created_at
        FROM events
        WHERE processed = 0
        ORDER BY id ASC
        LIMIT ?;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))

        var events: [IngestEvent] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let sourceKind = columnText(stmt, 1).flatMap { SourceKind(rawValue: $0) } ?? .file
                let hash = columnText(stmt, 2) ?? ""
                let rawText = columnText(stmt, 3) ?? ""
                let processed = sqlite3_column_int(stmt, 4) != 0
                let createdAt = columnText(stmt, 5) ?? ""
                events.append(IngestEvent(
                    id: id,
                    sourceKind: sourceKind,
                    contentHash: hash,
                    rawText: rawText,
                    processed: processed,
                    createdAt: createdAt
                ))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw HarnessDatabaseError.stepFailed(lastErrorMessage())
            }
        }
        return events
    }

    public func markEventsProcessed(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        let placeholders = ids.map { _ in "?" }.joined(separator: ", ")
        let sql = "UPDATE events SET processed = 1 WHERE id IN (\(placeholders));"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        for (index, id) in ids.enumerated() {
            sqlite3_bind_int64(stmt, Int32(index + 1), id)
        }
        try stepDone(stmt)
    }

    public func lookupWikiCache(surface: String) throws -> (cached: Bool, reading: String?) {
        let sql = "SELECT reading FROM wiki_cache WHERE surface = ? LIMIT 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, surface)
        if sqlite3_step(stmt) == SQLITE_ROW {
            let reading = sqlite3_column_type(stmt, 0) == SQLITE_NULL ? nil : columnText(stmt, 0)
            return (true, reading)
        }
        return (false, nil)
    }

    public func saveWikiCache(surface: String, reading: String?) throws {
        let now = Self.isoTimestamp()
        let sql = """
        INSERT INTO wiki_cache (surface, reading, checked_at)
        VALUES (?, ?, ?)
        ON CONFLICT(surface) DO UPDATE SET
            reading = excluded.reading,
            checked_at = excluded.checked_at;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, surface)
        bindOptionalText(stmt, 2, reading)
        bindText(stmt, 3, now)
        try stepDone(stmt)
    }

    public func recordSyncHistory(
        route: SyncRoute,
        entryCount: Int,
        success: Bool,
        message: String
    ) throws {
        let now = Self.isoTimestamp()
        let sql = """
        INSERT INTO sync_history (route, entry_count, success, message, created_at)
        VALUES (?, ?, ?, ?, ?);
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, route.rawValue)
        sqlite3_bind_int64(stmt, 2, Int64(entryCount))
        sqlite3_bind_int(stmt, 3, success ? 1 : 0)
        bindText(stmt, 4, message)
        bindText(stmt, 5, now)
        try stepDone(stmt)
    }

    public func latestSyncHistory() throws -> SyncRecord? {
        let sql = """
        SELECT id, route, entry_count, success, message, created_at
        FROM sync_history
        ORDER BY id DESC LIMIT 1;
        """
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        if sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let route = SyncRoute(rawValue: columnText(stmt, 1) ?? "") ?? .specialty
            let count = Int(sqlite3_column_int64(stmt, 2))
            let success = sqlite3_column_int(stmt, 3) != 0
            let message = columnText(stmt, 4) ?? ""
            let createdAt = columnText(stmt, 5) ?? ""
            return SyncRecord(
                id: id,
                route: route,
                entryCount: count,
                success: success,
                message: message,
                createdAt: createdAt
            )
        }
        return nil
    }

    // MARK: - Private Helpers

    private func findEntryID(reading: String, surface: String, route: SyncRoute) throws -> Int64? {
        let sql = "SELECT id FROM entries WHERE reading = ? AND surface = ? AND route = ? LIMIT 1;"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, reading)
        bindText(stmt, 2, surface)
        bindText(stmt, 3, route.rawValue)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int64(stmt, 0)
        }
        return nil
    }

    private func readEntry(_ stmt: OpaquePointer?) -> DictionaryEntry {
        let id = sqlite3_column_int64(stmt, 0)
        let reading = columnText(stmt, 1) ?? ""
        let surface = columnText(stmt, 2) ?? ""
        let pos = PartOfSpeech.normalize(columnText(stmt, 3))
        let route = SyncRoute(rawValue: columnText(stmt, 4) ?? "") ?? .specialty
        let status = EntryStatus(rawValue: columnText(stmt, 5) ?? "") ?? .pending
        let confidence: Double? = sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 6)
        let hitCount = Int(sqlite3_column_int64(stmt, 7))
        let expiresAt = columnText(stmt, 8)
        let sourceKind = columnText(stmt, 9).flatMap { SourceKind(rawValue: $0) }
        let sourceDetail = columnText(stmt, 10)
        let createdAt = columnText(stmt, 11) ?? ""
        let updatedAt = columnText(stmt, 12) ?? ""

        return DictionaryEntry(
            id: id,
            reading: reading,
            surface: surface,
            pos: pos,
            route: route,
            status: status,
            confidence: confidence,
            hitCount: hitCount,
            expiresAt: expiresAt,
            sourceKind: sourceKind,
            sourceDetail: sourceDetail,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    private func execute(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? lastErrorMessage()
            if let errMsg { sqlite3_free(errMsg) }
            throw HarnessDatabaseError.stepFailed(msg)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK else {
            throw HarnessDatabaseError.prepareFailed(lastErrorMessage())
        }
        return stmt
    }

    private func stepDone(_ stmt: OpaquePointer?) throws {
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE {
            throw HarnessDatabaseError.stepFailed(lastErrorMessage())
        }
    }

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value {
            bindText(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindOptionalDouble(_ stmt: OpaquePointer?, _ index: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, index, value)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "database closed" }
        return String(cString: sqlite3_errmsg(db))
    }

    public static func isoTimestamp(_ date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    public static func sha256Hex(_ string: String) -> String {
        let data = Array(string.utf8)
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return PureSHA256.hashHex(data)
        #endif
    }
}

#if !canImport(CryptoKit)
private enum PureSHA256 {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    static func hashHex(_ bytes: [UInt8]) -> String {
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
        ]

        var msg = bytes
        let bitLen = UInt64(bytes.count) &* 8
        msg.append(0x80)
        while (msg.count % 64) != 56 {
            msg.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            msg.append(UInt8((bitLen >> shift) & 0xff))
        }

        var w = [UInt32](repeating: 0, count: 64)
        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            for i in 0..<16 {
                let b = chunkStart + i * 4
                w[i] = (UInt32(msg[b]) << 24)
                    | (UInt32(msg[b + 1]) << 16)
                    | (UInt32(msg[b + 2]) << 8)
                    | UInt32(msg[b + 3])
            }
            for i in 16..<64 {
                let s0 = rightRotate(w[i - 15], 7) ^ rightRotate(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rightRotate(w[i - 2], 17) ^ rightRotate(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]

            for i in 0..<64 {
                let s1 = rightRotate(e, 6) ^ rightRotate(e, 11) ^ rightRotate(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rightRotate(a, 2) ^ rightRotate(a, 13) ^ rightRotate(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj

                hh = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }

            h[0] = h[0] &+ a
            h[1] = h[1] &+ b
            h[2] = h[2] &+ c
            h[3] = h[3] &+ d
            h[4] = h[4] &+ e
            h[5] = h[5] &+ f
            h[6] = h[6] &+ g
            h[7] = h[7] &+ hh
        }

        return h.map { String(format: "%08x", $0) }.joined()
    }

    private static func rightRotate(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }
}
#endif
