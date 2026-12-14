import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

public struct LearningDBSummary: Codable, Equatable, Sendable {
    public let name: String
    public let exists: Bool
    public let wordCount: Int
    public let lastSeedValue: Int64?

    public init(name: String, exists: Bool, wordCount: Int, lastSeedValue: Int64?) {
        self.name = name
        self.exists = exists
        self.wordCount = wordCount
        self.lastSeedValue = lastSeedValue
    }
}

public struct LearningConflict: Codable, Equatable, Sendable {
    public let reading: String
    public let surfaces: [String]

    public init(reading: String, surfaces: [String]) {
        self.reading = reading
        self.surfaces = surfaces
    }
}

public struct RecentLearnedItem: Codable, Equatable, Sendable {
    public let seed: Int64
    public let reading: String
    public let surface: String

    public init(seed: Int64, reading: String, surface: String) {
        self.seed = seed
        self.reading = reading
        self.surface = surface
    }
}

public struct LearningInspectionReport: Codable, Equatable, Sendable {
    public let directory: String
    public let databases: [LearningDBSummary]
    public let conflicts: [LearningConflict]
    public let recentEntries: [RecentLearnedItem]

    public init(
        directory: String,
        databases: [LearningDBSummary],
        conflicts: [LearningConflict],
        recentEntries: [RecentLearnedItem]
    ) {
        self.directory = directory
        self.databases = databases
        self.conflicts = conflicts
        self.recentEntries = recentEntries
    }
}

public final class LearningDBInspector {
    public static let knownDatabases = [
        "DynamicPhraseLexicon_ja_JP.db",
        "DynamicBigramPhraseLexicon_ja_JP.db",
        "DynamicPersonNameLexicon_ja_JP.db",
        "LexicalLearning_ja_JP.db",
        "NonLexicalLearning_ja_JP.db"
    ]

    public let directory: String

    public init(directory: String = LearningDBInspector.defaultDirectory()) {
        self.directory = directory
    }

    public static func defaultDirectory() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Dictionaries/JapaneseInputMethod"
    }

    public func inspect(recentLimit: Int = 0) throws -> LearningInspectionReport {
        var summaries: [LearningDBSummary] = []
        for name in Self.knownDatabases {
            let path = (directory as NSString).appendingPathComponent(name)
            summaries.append(try inspectSingleDB(name: name, path: path))
        }

        let phrasePath = (directory as NSString).appendingPathComponent("DynamicPhraseLexicon_ja_JP.db")
        let conflicts = try findConflicts(phraseDBPath: phrasePath)
        let recent = recentLimit > 0 ? try fetchRecentEntries(phraseDBPath: phrasePath, limit: recentLimit) : []

        return LearningInspectionReport(
            directory: directory,
            databases: summaries,
            conflicts: conflicts,
            recentEntries: recent
        )
    }

    private func inspectSingleDB(name: String, path: String) throws -> LearningDBSummary {
        guard FileManager.default.fileExists(atPath: path) else {
            return LearningDBSummary(name: name, exists: false, wordCount: 0, lastSeedValue: nil)
        }

        let handle = try openReadOnly(path: path)
        defer { sqlite3_close(handle) }

        let wordCount = querySingleInt(handle: handle, sql: "SELECT COUNT(*) FROM Words;") ?? 0
        let lastSeed = querySingleInt64(handle: handle, sql: "SELECT LastSeedValue FROM Assist LIMIT 1;")
        return LearningDBSummary(name: name, exists: true, wordCount: wordCount, lastSeedValue: lastSeed)
    }

    private func findConflicts(phraseDBPath: String) throws -> [LearningConflict] {
        guard FileManager.default.fileExists(atPath: phraseDBPath) else {
            return []
        }
        let handle = try openReadOnly(path: phraseDBPath)
        defer { sqlite3_close(handle) }

        var stmt: OpaquePointer?
        let sql = "SELECT Reading, Surface FROM Words;"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var grouped: [String: [String]] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let reading = decodeUTF16LEBlob(stmt, column: 0),
               let surface = decodeUTF16LEBlob(stmt, column: 1) {
                let normReading = CSVGenerator.normalizeReading(reading)
                let cleanSurface = surface.trimmingCharacters(in: .whitespacesAndNewlines)
                if !(grouped[normReading]?.contains(cleanSurface) ?? false) {
                    grouped[normReading, default: []].append(cleanSurface)
                }
            }
        }

        return grouped
            .filter { $0.value.count >= 2 }
            .sorted { $0.key < $1.key }
            .map { LearningConflict(reading: $0.key, surfaces: $0.value) }
    }

    private func fetchRecentEntries(phraseDBPath: String, limit: Int) throws -> [RecentLearnedItem] {
        guard FileManager.default.fileExists(atPath: phraseDBPath) else {
            return []
        }
        let handle = try openReadOnly(path: phraseDBPath)
        defer { sqlite3_close(handle) }

        var stmt: OpaquePointer?
        let sql = "SELECT Seed, Reading, Surface FROM Words ORDER BY Seed DESC LIMIT ?;"
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, Int64(limit))

        var items: [RecentLearnedItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let seed = sqlite3_column_int64(stmt, 0)
            let reading = decodeUTF16LEBlob(stmt, column: 1) ?? ""
            let surface = decodeUTF16LEBlob(stmt, column: 2) ?? ""
            items.append(RecentLearnedItem(seed: seed, reading: reading, surface: surface))
        }
        return items
    }

    private func openReadOnly(path: String) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
            if let handle { sqlite3_close(handle) }
            throw HarnessDatabaseError.openFailed(msg)
        }
        return opened
    }

    private func querySingleInt(handle: OpaquePointer, sql: String) -> Int? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return nil
        }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    private func querySingleInt64(handle: OpaquePointer, sql: String) -> Int64? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return nil
        }
        return sqlite3_column_int64(stmt, 0)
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
