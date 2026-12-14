import Foundation

public final class SyncOrchestrator {
    private let database: HarnessDatabase
    private let backend: DictionarySyncBackend
    private let prewarmer: DictionaryPrewarmer

    public init(
        database: HarnessDatabase,
        backend: DictionarySyncBackend,
        prewarmer: DictionaryPrewarmer = MecabraPrewarmer()
    ) {
        self.database = database
        self.backend = backend
        self.prewarmer = prewarmer
    }

    public func syncSpecialty(
        dryRun: Bool = false,
        restartIME: Bool = true,
        prewarm: Bool = false
    ) throws -> SyncResult {
        let entries = try database.listSyncableEntries(route: .specialty)
        let newlyApproved = entries.filter { $0.status == .approved }
        let shouldPrewarm = !dryRun && prewarm && !newlyApproved.isEmpty

        do {
            // Defer IME restart until after prewarm when prewarming is active.
            let syncResult = try backend.sync(
                entries: entries,
                dryRun: dryRun,
                restartIME: shouldPrewarm ? false : restartIME
            )

            var prewarmResult: PrewarmResult?
            var finalRestartedIME = syncResult.restartedIME

            if shouldPrewarm {
                // Stop IM process before writing to DynamicPhraseLexicon_ja_JP.db to avoid SQLite lock contention.
                try? backend.restartIME()
                do {
                    prewarmResult = try prewarmer.prewarm(
                        entries: newlyApproved,
                        dictionaryPath: syncResult.outputPath
                    )
                } catch {
                    prewarmResult = PrewarmResult(
                        attemptedCount: newlyApproved.count,
                        warmedCount: 0,
                        skipped: true,
                        message: "Prewarm failed (skipped): \(error.localizedDescription)"
                    )
                }

                if restartIME {
                    try backend.restartIME()
                    finalRestartedIME = true
                }
            }

            let combinedResult = SyncResult(
                route: syncResult.route,
                entryCount: syncResult.entryCount,
                skippedCount: syncResult.skippedCount,
                dryRun: syncResult.dryRun,
                replacedExisting: syncResult.replacedExisting,
                restartedIME: finalRestartedIME,
                outputPath: syncResult.outputPath,
                csvPreview: syncResult.csvPreview,
                message: syncResult.message,
                prewarmResult: prewarmResult
            )

            if !dryRun {
                let idsToMarkSynced = newlyApproved.map { $0.id }
                try database.markEntriesSynced(ids: idsToMarkSynced)
                let historyMessage = prewarmResult.map { "\(combinedResult.message) | \($0.message)" } ?? combinedResult.message
                try database.recordSyncHistory(
                    route: .specialty,
                    entryCount: combinedResult.entryCount,
                    success: true,
                    message: historyMessage
                )
            }
            return combinedResult
        } catch {
            if !dryRun {
                try? database.recordSyncHistory(
                    route: .specialty,
                    entryCount: entries.count,
                    success: false,
                    message: error.localizedDescription
                )
            }
            throw error
        }
    }

    public func uninstall() throws -> String {
        try backend.uninstall()
    }

    public func diagnose() -> DiagnosticReport {
        backend.diagnose()
    }
}
