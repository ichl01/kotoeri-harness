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
        prewarm: Bool = false,
        prewarmAll: Bool = false
    ) throws -> SyncResult {
        let entries = try database.listSyncableEntries(route: .specialty)
        let newlyApproved = entries.filter { $0.status == .approved }
        let prewarmRequested = !dryRun && (prewarm || prewarmAll)
        let prewarmTargets = prewarmAll
            ? entries.filter { $0.status == .approved || $0.status == .synced }
            : newlyApproved
        let shouldPrewarm = prewarmRequested && !prewarmTargets.isEmpty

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
                        entries: prewarmTargets,
                        dictionaryPath: syncResult.outputPath
                    )
                } catch {
                    prewarmResult = PrewarmResult(
                        attemptedCount: prewarmTargets.count,
                        warmedCount: 0,
                        skipped: true,
                        message: "Prewarm failed (skipped): \(error.localizedDescription)"
                    )
                }

                if restartIME {
                    try backend.restartIME()
                    finalRestartedIME = true
                }
            } else if prewarmRequested {
                prewarmResult = PrewarmResult(
                    attemptedCount: 0,
                    warmedCount: 0,
                    skipped: true,
                    message: "Prewarm skipped (0 newly approved entries; use --prewarm-all to include synced entries)."
                )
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
