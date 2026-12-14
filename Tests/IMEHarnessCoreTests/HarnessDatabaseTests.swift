import Testing
@testable import IMEHarnessCore

@Suite("HarnessDatabase")
struct HarnessDatabaseTests {
    @Test("Upsert increments hitCount and transitions status")
    func upsertHitCountAndStatusTransitions() throws {
        let db = try HarnessDatabase(path: ":memory:")

        let first = try db.upsertEntry(
            reading: "アンティ",
            surface: "Anti",
            pos: .commonNoun,
            status: .pending,
            confidence: 0.8,
            sourceKind: .file
        )
        #expect(first.reading == "あんてぃ")
        #expect(first.hitCount == 1)
        #expect(first.status == .pending)

        let second = try db.upsertEntry(
            reading: "あんてぃ",
            surface: "Anti",
            pos: .organizationName,
            status: .approved,
            confidence: 0.95,
            sourceKind: .manual
        )
        #expect(second.id == first.id)
        #expect(second.hitCount == 2)
        #expect(second.status == .approved)
        #expect(second.pos == .organizationName)

        let syncable = try db.listSyncableEntries(route: .specialty)
        #expect(syncable.count == 1)

        try db.markEntriesSynced(ids: [second.id])
        let afterSync = try db.getEntry(id: second.id)
        #expect(afterSync.status == .synced)

        let reAdded = try db.upsertEntry(
            reading: "あんてぃ",
            surface: "Anti",
            pos: .organizationName,
            status: .approved,
            sourceKind: .manual
        )
        #expect(reAdded.status == .approved)
        #expect(reAdded.hitCount == 3)

        try db.removeEntry(id: second.id)
        #expect(try db.listEntries().isEmpty)
    }

    @Test("Event deduplication and sync history recording")
    func eventDeduplicationAndSyncHistory() throws {
        let db = try HarnessDatabase(path: ":memory:")

        let e1 = try db.recordEventIfNew(sourceKind: .file, rawText: "同じテキスト")
        #expect(e1.inserted)

        let e2 = try db.recordEventIfNew(sourceKind: .file, rawText: "同じテキスト")
        #expect(!e2.inserted)
        #expect(e1.hash == e2.hash)

        try db.recordSyncHistory(route: .specialty, entryCount: 3, success: true, message: "OK")
        let latest = try db.latestSyncHistory()
        #expect(latest?.entryCount == 3)
        #expect(latest?.success == true)
    }
}
