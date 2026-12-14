import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

public struct LearnedEntry: Equatable, Hashable, Sendable {
    public let reading: String
    public let surface: String

    public init(reading: String, surface: String) {
        self.reading = reading
        self.surface = surface
    }
}

public protocol LearningDBReader: Sendable {
    func readLearnedEntries() throws -> [LearnedEntry]
}

public final class SQLiteLearningDBReader: LearningDBReader, @unchecked Sendable {
    public let dbPath: String

    public init(dbPath: String = SQLiteLearningDBReader.defaultDBPath()) {
        self.dbPath = dbPath
    }

    public static func defaultDBPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Dictionaries/JapaneseInputMethod/DynamicPhraseLexicon_ja_JP.db"
    }

    public func readLearnedEntries() throws -> [LearnedEntry] {
        guard FileManager.default.fileExists(atPath: dbPath) else {
            return []
        }

        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let handle { sqlite3_close(handle) }
            throw HarnessDatabaseError.openFailed(msg)
        }
        defer { sqlite3_close(opened) }

        var stmt: OpaquePointer?
        let sql = "SELECT Reading, Surface FROM Words;"
        guard sqlite3_prepare_v2(opened, sql, -1, &stmt, nil) == SQLITE_OK else {
            let msg = String(cString: sqlite3_errmsg(opened))
            throw HarnessDatabaseError.prepareFailed(msg)
        }
        defer { sqlite3_finalize(stmt) }

        var entries: [LearnedEntry] = []
        while true {
            let stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_ROW {
                if let reading = decodeUTF16LEBlob(stmt, column: 0),
                   let surface = decodeUTF16LEBlob(stmt, column: 1) {
                    entries.append(LearnedEntry(
                        reading: CSVGenerator.normalizeReading(reading),
                        surface: surface.trimmingCharacters(in: .whitespacesAndNewlines)
                    ))
                }
            } else if stepRC == SQLITE_DONE {
                break
            } else {
                let msg = String(cString: sqlite3_errmsg(opened))
                throw HarnessDatabaseError.stepFailed(msg)
            }
        }
        return entries
    }

    private func decodeUTF16LEBlob(_ stmt: OpaquePointer?, column: Int32) -> String? {
        let byteCount = Int(sqlite3_column_bytes(stmt, column))
        guard byteCount > 0, let rawPtr = sqlite3_column_blob(stmt, column) else {
            return nil
        }
        let data = Data(bytes: rawPtr, count: byteCount)
        return String(data: data, encoding: .utf16LittleEndian)
    }
}

public struct ReconcileResult: Codable, Equatable, Sendable {
    public let promotedIDs: [Int64]
    public let rejectedExpiredIDs: [Int64]
    public let rejectedConflictedIDs: [Int64]
    public let remainingTrialCount: Int

    public init(
        promotedIDs: [Int64],
        rejectedExpiredIDs: [Int64],
        rejectedConflictedIDs: [Int64],
        remainingTrialCount: Int
    ) {
        self.promotedIDs = promotedIDs
        self.rejectedExpiredIDs = rejectedExpiredIDs
        self.rejectedConflictedIDs = rejectedConflictedIDs
        self.remainingTrialCount = remainingTrialCount
    }
}

public final class LearningDBReconciler {
    private let reader: LearningDBReader

    public init(reader: LearningDBReader = SQLiteLearningDBReader()) {
        self.reader = reader
    }

    public func reconcile(
        database: HarnessDatabase,
        ttlDays: Int = 14,
        now: Date = Date()
    ) throws -> ReconcileResult {
        let trialEntries = try database.listEntries(status: .trial, route: .specialty)
        if trialEntries.isEmpty {
            return ReconcileResult(
                promotedIDs: [],
                rejectedExpiredIDs: [],
                rejectedConflictedIDs: [],
                remainingTrialCount: 0
            )
        }

        let learned = try reader.readLearnedEntries()
        var learnedPairs = Set<LearnedEntry>()
        var surfacesByReading: [String: Set<String>] = [:]
        for item in learned {
            let norm = LearnedEntry(
                reading: CSVGenerator.normalizeReading(item.reading),
                surface: item.surface.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            learnedPairs.insert(norm)
            surfacesByReading[norm.reading, default: []].insert(norm.surface)
        }

        var promotedIDs: [Int64] = []
        var rejectedExpiredIDs: [Int64] = []
        var rejectedConflictedIDs: [Int64] = []
        var remaining = 0

        for entry in trialEntries {
            let normReading = CSVGenerator.normalizeReading(entry.reading)
            let normSurface = entry.surface.trimmingCharacters(in: .whitespacesAndNewlines)
            let pair = LearnedEntry(reading: normReading, surface: normSurface)

            if learnedPairs.contains(pair) {
                try database.updateEntryStatus(id: entry.id, status: .approved)
                promotedIDs.append(entry.id)
                continue
            }

            if let learnedSurfaces = surfacesByReading[normReading], !learnedSurfaces.isEmpty {
                try database.updateEntryStatus(id: entry.id, status: .rejected)
                rejectedConflictedIDs.append(entry.id)
                continue
            }

            if isExpired(entry: entry, ttlDays: ttlDays, now: now) {
                try database.updateEntryStatus(id: entry.id, status: .rejected)
                rejectedExpiredIDs.append(entry.id)
                continue
            }

            remaining += 1
        }

        return ReconcileResult(
            promotedIDs: promotedIDs,
            rejectedExpiredIDs: rejectedExpiredIDs,
            rejectedConflictedIDs: rejectedConflictedIDs,
            remainingTrialCount: remaining
        )
    }

    private func isExpired(entry: DictionaryEntry, ttlDays: Int, now: Date) -> Bool {
        if let expiresAt = entry.expiresAt, let expiryDate = parseISO8601(expiresAt) {
            return now >= expiryDate
        }
        if let createdDate = parseISO8601(entry.createdAt) {
            let cutoff = createdDate.addingTimeInterval(TimeInterval(ttlDays) * 86_400)
            return now >= cutoff
        }
        return false
    }

    private func parseISO8601(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: raw)
    }
}
