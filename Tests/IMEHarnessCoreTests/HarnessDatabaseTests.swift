import XCTest
@testable import IMEHarnessCore

final class HarnessDatabaseTests: XCTestCase {
    func testUpsertHitCountAndStatusTransitions() throws {
        let db = try HarnessDatabase(path: ":memory:")

        let first = try db.upsertEntry(
            reading: "アンティ",
            surface: "Anti",
            pos: .commonNoun,
            status: .pending,
            confidence: 0.8,
            sourceKind: .file
        )
        XCTAssertEqual(first.reading, "あんてぃ")
        XCTAssertEqual(first.hitCount, 1)
        XCTAssertEqual(first.status, .pending)

        // Upserting the same reading+surface+route increments hit_count
        let second = try db.upsertEntry(
            reading: "あんてぃ",
            surface: "Anti",
            pos: .organizationName,
            status: .approved,
            confidence: 0.95,
            sourceKind: .manual
        )
        XCTAssertEqual(second.id, first.id)
        XCTAssertEqual(second.hitCount, 2)
        XCTAssertEqual(second.status, .approved)
        XCTAssertEqual(second.pos, .organizationName)

        let syncable = try db.listSyncableEntries(route: .specialty)
        XCTAssertEqual(syncable.count, 1)

        try db.markEntriesSynced(ids: [second.id])
        let afterSync = try db.getEntry(id: second.id)
        XCTAssertEqual(afterSync.status, .synced)

        try db.removeEntry(id: second.id)
        XCTAssertTrue(try db.listEntries().isEmpty)
    }

    func testEventDeduplicationAndSyncHistory() throws {
        let db = try HarnessDatabase(path: ":memory:")

        let e1 = try db.recordEventIfNew(sourceKind: .file, rawText: "同じテキスト")
        XCTAssertTrue(e1.inserted)

        let e2 = try db.recordEventIfNew(sourceKind: .file, rawText: "同じテキスト")
        XCTAssertFalse(e2.inserted)
        XCTAssertEqual(e1.hash, e2.hash)

        try db.recordSyncHistory(route: .specialty, entryCount: 3, success: true, message: "OK")
        let latest = try db.latestSyncHistory()
        XCTAssertEqual(latest?.entryCount, 3)
        XCTAssertEqual(latest?.success, true)
    }
}
