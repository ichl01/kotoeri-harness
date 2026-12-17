import Foundation

public struct CLIOutput: Equatable, Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public final class CLIApp {
    public static let version = "0.1.0"

    private let databaseProvider: () throws -> HarnessDatabase
    private var cachedDatabase: HarnessDatabase?
    private let backend: DictionarySyncBackend
    private let prewarmer: DictionaryPrewarmer
    private let learningDBReader: LearningDBReader
    private let config: HarnessConfig
    private let transport: HTTPTransport
    private let stdinProvider: () -> String

    public convenience init(
        database: HarnessDatabase,
        backend: DictionarySyncBackend,
        prewarmer: DictionaryPrewarmer = MecabraPrewarmer(),
        learningDBReader: LearningDBReader = SQLiteLearningDBReader(),
        config: HarnessConfig,
        transport: HTTPTransport = URLSessionHTTPTransport(),
        stdinProvider: @escaping () -> String = {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        }
    ) {
        self.init(
            databaseProvider: { database },
            backend: backend,
            prewarmer: prewarmer,
            learningDBReader: learningDBReader,
            config: config,
            transport: transport,
            stdinProvider: stdinProvider
        )
    }

    public init(
        databaseProvider: @escaping () throws -> HarnessDatabase,
        backend: DictionarySyncBackend,
        prewarmer: DictionaryPrewarmer = MecabraPrewarmer(),
        learningDBReader: LearningDBReader = SQLiteLearningDBReader(),
        config: HarnessConfig,
        transport: HTTPTransport = URLSessionHTTPTransport(),
        stdinProvider: @escaping () -> String = {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        }
    ) {
        self.databaseProvider = databaseProvider
        self.backend = backend
        self.prewarmer = prewarmer
        self.learningDBReader = learningDBReader
        self.config = config
        self.transport = transport
        self.stdinProvider = stdinProvider
    }

    private func requireDatabase() throws -> HarnessDatabase {
        if let cachedDatabase {
            return cachedDatabase
        }
        let db = try databaseProvider()
        cachedDatabase = db
        return db
    }

    public func run(arguments: [String]) -> CLIOutput {
        let args = Array(arguments.dropFirst())
        guard let subcommand = args.first else {
            return CLIOutput(exitCode: 0, stdout: Self.helpText())
        }
        let rest = Array(args.dropFirst())

        do {
            switch subcommand {
            case "--help", "-h", "help":
                return CLIOutput(exitCode: 0, stdout: Self.helpText())
            case "--version", "-v", "version":
                return CLIOutput(exitCode: 0, stdout: "kotoeri-harness \(Self.version)\n")
            case "add":
                return try handleAdd(rest)
            case "list":
                return try handleList(rest)
            case "approve":
                return try handleApprove(rest)
            case "remove":
                return try handleRemove(rest)
            case "ingest":
                return try handleIngest(rest)
            case "sync":
                return try handleSync(rest)
            case "reconcile":
                return try handleReconcile(rest)
            case "daemon":
                return try handleDaemon(rest)
            case "inspect-learning":
                return try handleInspectLearning(rest)
            case "service":
                return try handleService(rest)
            case "status":
                return try handleStatus()
            case "doctor":
                return handleDoctor()
            case "uninstall":
                return try handleUninstall()
            default:
                return CLIOutput(
                    exitCode: 1,
                    stderr: "Unknown command: \(subcommand)\n\n\(Self.helpText())"
                )
            }
        } catch {
            return CLIOutput(exitCode: 1, stderr: "Error: \(error.localizedDescription)\n")
        }
    }

    private func handleAdd(_ args: [String]) throws -> CLIOutput {
        var positional: [String] = []
        var pos: PartOfSpeech = .commonNoun
        var noSync = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--pos" {
                i += 1
                guard i < args.count else {
                    return CLIOutput(exitCode: 1, stderr: "Missing value for --pos\n")
                }
                pos = PartOfSpeech.normalize(args[i])
            } else if arg == "--no-sync" {
                noSync = true
            } else if arg.hasPrefix("-") {
                return CLIOutput(exitCode: 1, stderr: "Unknown option: \(arg)\n")
            } else {
                positional.append(arg)
            }
            i += 1
        }

        guard positional.count >= 2 else {
            return CLIOutput(
                exitCode: 1,
                stderr: "Usage: kotoeri-harness add <reading> <surface> [--pos 普通名詞] [--no-sync]\n"
            )
        }

        let database = try requireDatabase()
        let reading = try CSVGenerator.validateReading(positional[0])
        let surface = try CSVGenerator.validateSurface(positional[1])
        let entry = try database.upsertEntry(
            reading: reading,
            surface: surface,
            pos: pos,
            route: .specialty,
            status: .approved,
            sourceKind: .manual
        )

        var lines = ["Added [\(entry.id)] \(entry.reading) -> \(entry.surface) (\(entry.pos.rawValue)) [\(entry.status.rawValue)]"]
        if !noSync {
            let orchestrator = SyncOrchestrator(database: database, backend: backend, prewarmer: prewarmer)
            let result = try orchestrator.syncSpecialty(dryRun: false, restartIME: true)
            lines.append(result.message)
        }
        return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    private func handleList(_ args: [String]) throws -> CLIOutput {
        var statusFilter: EntryStatus?
        var asJSON = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--status" {
                i += 1
                guard i < args.count else {
                    return CLIOutput(exitCode: 1, stderr: "Missing value for --status\n")
                }
                let raw = args[i].lowercased()
                if raw != "all" {
                    guard let parsed = EntryStatus(rawValue: raw) else {
                        return CLIOutput(exitCode: 1, stderr: "Invalid status: \(args[i])\n")
                    }
                    statusFilter = parsed
                }
            } else if arg == "--json" {
                asJSON = true
            } else {
                return CLIOutput(exitCode: 1, stderr: "Unknown option: \(arg)\n")
            }
            i += 1
        }

        let database = try requireDatabase()
        let entries = try database.listEntries(status: statusFilter, route: .specialty)
        if asJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(entries)
            let jsonText = String(data: data, encoding: .utf8) ?? "[]"
            return CLIOutput(exitCode: 0, stdout: jsonText + "\n")
        }

        if entries.isEmpty {
            return CLIOutput(exitCode: 0, stdout: "(no entries)\n")
        }

        let lines = entries.map { entry in
            "[\(entry.id)] \(entry.status.rawValue) | \(entry.reading) -> \(entry.surface) (\(entry.pos.rawValue)) hits=\(entry.hitCount)"
        }
        return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    private func handleApprove(_ args: [String]) throws -> CLIOutput {
        guard let target = args.first else {
            return CLIOutput(exitCode: 1, stderr: "Usage: kotoeri-harness approve <id|--all>\n")
        }
        let database = try requireDatabase()
        if target == "--all" {
            let count = try database.approveAllPending()
            return CLIOutput(exitCode: 0, stdout: "Approved \(count) pending entries.\n")
        }
        guard let id = Int64(target) else {
            return CLIOutput(exitCode: 1, stderr: "Invalid entry id: \(target)\n")
        }
        let updated = try database.approveEntry(id: id)
        return CLIOutput(exitCode: 0, stdout: "Approved [\(updated.id)] \(updated.reading) -> \(updated.surface)\n")
    }

    private func handleRemove(_ args: [String]) throws -> CLIOutput {
        var idArg: String?
        var shouldSync = false
        for arg in args {
            if arg == "--sync" {
                shouldSync = true
            } else if idArg == nil && !arg.hasPrefix("-") {
                idArg = arg
            } else {
                return CLIOutput(exitCode: 1, stderr: "Unknown option: \(arg)\n")
            }
        }
        guard let idStr = idArg, let id = Int64(idStr) else {
            return CLIOutput(exitCode: 1, stderr: "Usage: kotoeri-harness remove <id> [--sync]\n")
        }

        let database = try requireDatabase()
        try database.removeEntry(id: id)
        var lines = ["Removed entry \(id)."]
        if shouldSync {
            let orchestrator = SyncOrchestrator(database: database, backend: backend, prewarmer: prewarmer)
            let result = try orchestrator.syncSpecialty(dryRun: false, restartIME: true)
            lines.append(result.message)
        }
        return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    private func handleIngest(_ args: [String]) throws -> CLIOutput {
        var inputTarget: String?
        var providerOverride: LLMProvider?
        var autoApprove = false
        var autoTrial = false
        var enableWiki: Bool?

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--provider" {
                i += 1
                guard i < args.count, let parsed = LLMProvider(rawValue: args[i].lowercased()) else {
                    return CLIOutput(exitCode: 1, stderr: "Invalid --provider (expected auto, rule, gemini, ollama, openai, anthropic, or apple)\n")
                }
                providerOverride = parsed
            } else if arg == "--auto-approve" {
                autoApprove = true
            } else if arg == "--auto-trial" {
                autoTrial = true
            } else if arg == "--wiki" {
                enableWiki = true
            } else if inputTarget == nil {
                inputTarget = arg
            } else {
                return CLIOutput(exitCode: 1, stderr: "Unexpected argument: \(arg)\n")
            }
            i += 1
        }

        guard let target = inputTarget else {
            return CLIOutput(
                exitCode: 1,
                stderr: "Usage: kotoeri-harness ingest <file|-> [--provider auto|rule|gemini|ollama|openai|anthropic|apple] [--auto-approve|--auto-trial]\n"
            )
        }

        let rawText: String
        let sourceDetail: String
        if target == "-" {
            rawText = stdinProvider()
            sourceDetail = "stdin"
        } else {
            rawText = try String(contentsOfFile: target, encoding: .utf8)
            sourceDetail = target
        }

        let database = try requireDatabase()
        let eventResult = try database.recordEventIfNew(sourceKind: .file, rawText: rawText, processed: false)
        if !eventResult.inserted {
            return CLIOutput(exitCode: 0, stdout: "Skipped duplicate input (already ingested).\n")
        }

        let extractor = TermExtractor(config: config, transport: transport)
        let candidates = try extractor.extract(
            from: rawText,
            providerOverride: providerOverride,
            enableWikiOverride: enableWiki,
            database: database
        )

        var addedCount = 0
        var skippedCount = 0
        let trialExpiry = HarnessDatabase.isoTimestamp(Date().addingTimeInterval(14 * 86_400))
        for candidate in candidates {
            do {
                let validReading = try CSVGenerator.validateReading(candidate.reading)
                let validSurface = try CSVGenerator.validateSurface(candidate.surface)
                let pos = PartOfSpeech.normalize(candidate.pos)
                let entryStatus: EntryStatus
                let expiresAt: String?
                if autoApprove {
                    entryStatus = .approved
                    expiresAt = nil
                } else if autoTrial {
                    if candidate.confidence >= 0.90 {
                        entryStatus = .approved
                        expiresAt = nil
                    } else {
                        entryStatus = .trial
                        expiresAt = trialExpiry
                    }
                } else {
                    entryStatus = .pending
                    expiresAt = nil
                }
                _ = try database.upsertEntry(
                    reading: validReading,
                    surface: validSurface,
                    pos: pos,
                    route: .specialty,
                    status: entryStatus,
                    confidence: candidate.confidence,
                    expiresAt: expiresAt,
                    sourceKind: .file,
                    sourceDetail: sourceDetail
                )
                addedCount += 1
            } catch {
                skippedCount += 1
            }
        }
        try database.markEventProcessed(hash: eventResult.hash)

        let modeLabel = autoApprove ? "approved" : (autoTrial ? "auto-trial" : "pending")
        return CLIOutput(
            exitCode: 0,
            stdout: "Ingested \(addedCount) candidates (\(skippedCount) skipped) as \(modeLabel).\n"
        )
    }

    private func handleSync(_ args: [String]) throws -> CLIOutput {
        var dryRun = false
        var restartIME = true
        var prewarm = false
        var prewarmAll = false
        for arg in args {
            switch arg {
            case "--dry-run":
                dryRun = true
            case "--no-restart":
                restartIME = false
            case "--prewarm":
                prewarm = true
            case "--prewarm-all":
                prewarmAll = true
            default:
                return CLIOutput(exitCode: 1, stderr: "Unknown option: \(arg)\n")
            }
        }

        let database = try requireDatabase()
        let orchestrator = SyncOrchestrator(database: database, backend: backend, prewarmer: prewarmer)
        let result = try orchestrator.syncSpecialty(
            dryRun: dryRun,
            restartIME: restartIME,
            prewarm: prewarm,
            prewarmAll: prewarmAll
        )

        var lines = [result.message]
        if let prewarmResult = result.prewarmResult {
            lines.append(prewarmResult.message)
        }
        if let preview = result.csvPreview, !preview.isEmpty {
            lines.append("--- CSV Preview ---")
            lines.append(preview.trimmingCharacters(in: .newlines))
        }
        return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    private func handleReconcile(_ args: [String]) throws -> CLIOutput {
        var ttlDays = 14
        var shouldSync = false
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--ttl-days" {
                i += 1
                guard i < args.count, let days = Int(args[i]), days > 0 else {
                    return CLIOutput(exitCode: 1, stderr: "Invalid --ttl-days value\n")
                }
                ttlDays = days
            } else if arg == "--sync" {
                shouldSync = true
            } else {
                return CLIOutput(exitCode: 1, stderr: "Unknown option: \(arg)\n")
            }
            i += 1
        }

        let database = try requireDatabase()
        let reconciler = LearningDBReconciler(reader: learningDBReader)
        let res = try reconciler.reconcile(database: database, ttlDays: ttlDays)
        var lines = [
            "Reconciled trial entries: promoted=\(res.promotedIDs.count), rejected_conflicted=\(res.rejectedConflictedIDs.count), rejected_expired=\(res.rejectedExpiredIDs.count), remaining_trial=\(res.remainingTrialCount)"
        ]
        if shouldSync {
            let orchestrator = SyncOrchestrator(database: database, backend: backend, prewarmer: prewarmer)
            let syncRes = try orchestrator.syncSpecialty(dryRun: false, restartIME: true)
            lines.append(syncRes.message)
        }
        return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    private func handleDaemon(_ args: [String]) throws -> CLIOutput {
        var port = 48123
        var intervalSeconds: TimeInterval = 300
        var enableClipboard = true
        var enableRetype = false
        var prewarm = false
        var enableWiki: Bool?
        var once = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--port":
                i += 1
                guard i < args.count, let parsed = Int(args[i]), parsed > 0 && parsed <= 65535 else {
                    return CLIOutput(exitCode: 1, stderr: "Invalid --port value\n")
                }
                port = parsed
            case "--interval":
                i += 1
                guard i < args.count, let parsed = TimeInterval(args[i]), parsed > 0 else {
                    return CLIOutput(exitCode: 1, stderr: "Invalid --interval value\n")
                }
                intervalSeconds = parsed
            case "--no-clipboard":
                enableClipboard = false
            case "--retype":
                enableRetype = true
            case "--prewarm":
                prewarm = true
            case "--wiki":
                enableWiki = true
            case "--once":
                once = true
            default:
                return CLIOutput(exitCode: 1, stderr: "Unknown option: \(arg)\n")
            }
            i += 1
        }

        let database = try requireDatabase()
        if once {
            let processor = DaemonBatchProcessor(
                database: database,
                backend: backend,
                prewarmer: prewarmer,
                learningDBReader: learningDBReader,
                config: config,
                transport: transport
            )
            let res = try processor.runOnce(prewarm: prewarm, enableWiki: enableWiki)
            return CLIOutput(
                exitCode: 0,
                stdout: "Daemon batch complete: events=\(res.processedEvents), added=\(res.addedCandidates), promoted=\(res.promotedTrials), rejected=\(res.rejectedTrials), synced=\(res.synced)\n"
            )
        }

        let runner = DaemonRunner(
            database: database,
            backend: backend,
            prewarmer: prewarmer,
            learningDBReader: learningDBReader,
            config: config,
            transport: transport,
            port: port,
            intervalSeconds: intervalSeconds,
            enableClipboard: enableClipboard,
            enableRetype: enableRetype,
            prewarm: prewarm,
            enableWiki: enableWiki
        )
        try runner.runForever()
        return CLIOutput(exitCode: 0, stdout: "Daemon stopped.\n")
    }

    private func handleInspectLearning(_ args: [String]) throws -> CLIOutput {
        var dir = LearningDBInspector.defaultDirectory()
        var recentLimit = 0
        var asJSON = false

        var i = 0
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--dir":
                i += 1
                guard i < args.count else {
                    return CLIOutput(exitCode: 1, stderr: "Missing value for --dir\n")
                }
                dir = (args[i] as NSString).expandingTildeInPath
            case "--recent":
                i += 1
                guard i < args.count, let n = Int(args[i]), n >= 0 else {
                    return CLIOutput(exitCode: 1, stderr: "Invalid --recent value\n")
                }
                recentLimit = n
            case "--json":
                asJSON = true
            default:
                return CLIOutput(exitCode: 1, stderr: "Unknown option: \(arg)\n")
            }
            i += 1
        }

        let inspector = LearningDBInspector(directory: dir)
        let report = try inspector.inspect(recentLimit: recentLimit)

        if asJSON {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            let jsonText = String(data: data, encoding: .utf8) ?? "{}"
            return CLIOutput(exitCode: 0, stdout: jsonText + "\n")
        }

        var lines = ["Directory: \(report.directory)"]
        for db in report.databases {
            if db.exists {
                let seedStr = db.lastSeedValue.map(String.init) ?? "-"
                lines.append("  \(db.name): words=\(db.wordCount), last_seed=\(seedStr)")
            } else {
                lines.append("  \(db.name): (missing)")
            }
        }
        lines.append("Conflicts (same reading, multiple surfaces): \(report.conflicts.count)")
        for conflict in report.conflicts.prefix(20) {
            lines.append("  \(conflict.reading): \(conflict.surfaces.joined(separator: " / "))")
        }
        if !report.recentEntries.isEmpty {
            lines.append("Recent learned entries:")
            for item in report.recentEntries {
                lines.append("  [seed=\(item.seed)] \(item.reading) -> \(item.surface)")
            }
        }
        return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    private func handleStatus() throws -> CLIOutput {
        let database = try requireDatabase()
        let counts = try database.countsByStatus()
        let latestSync = try database.latestSyncHistory()
        var lines = [
            "Database: \(config.databasePath)",
            "Provider: \(config.provider.rawValue) (\(config.model))",
            "Entries: pending=\(counts[.pending] ?? 0), trial=\(counts[.trial] ?? 0), approved=\(counts[.approved] ?? 0), synced=\(counts[.synced] ?? 0), rejected=\(counts[.rejected] ?? 0)"
        ]
        if let latestSync {
            lines.append("Last sync: \(latestSync.createdAt) success=\(latestSync.success) entries=\(latestSync.entryCount) (\(latestSync.message))")
        } else {
            lines.append("Last sync: never")
        }
        return CLIOutput(exitCode: 0, stdout: lines.joined(separator: "\n") + "\n")
    }

    private func handleDoctor() -> CLIOutput {
        let report = backend.diagnose()
        let lines = report.checks.map { check in
            let label: String
            if !check.passed {
                label = "NG"
            } else if check.warning {
                label = "WARN"
            } else {
                label = "OK"
            }
            return "[\(label)] \(check.name): \(check.detail)"
        }
        return CLIOutput(exitCode: report.allPassed ? 0 : 1, stdout: lines.joined(separator: "\n") + "\n")
    }

    private func handleUninstall() throws -> CLIOutput {
        let message = try backend.uninstall()
        return CLIOutput(exitCode: 0, stdout: message + "\n")
    }

    private func handleService(_ args: [String]) throws -> CLIOutput {
        guard let action = args.first else {
            return CLIOutput(
                exitCode: 1,
                stderr: "Usage: kotoeri-harness service <install|uninstall|status> [options]\n"
            )
        }
        let rest = Array(args.dropFirst())
        switch action {
        case "install":
            var binaryPath = CommandLine.arguments.first ?? "/usr/local/bin/kotoeri-harness"
            var port = 48123
            var intervalSeconds = 300
            var enableClipboard = true
            var enableRetype = false
            var prewarm = false
            var enableWiki = false
            var printOnly = false

            var i = 0
            while i < rest.count {
                let arg = rest[i]
                switch arg {
                case "--binary":
                    i += 1
                    guard i < rest.count else {
                        return CLIOutput(exitCode: 1, stderr: "Missing value for --binary\n")
                    }
                    binaryPath = (rest[i] as NSString).expandingTildeInPath
                case "--port":
                    i += 1
                    guard i < rest.count, let parsed = Int(rest[i]), parsed > 0 && parsed <= 65535 else {
                        return CLIOutput(exitCode: 1, stderr: "Invalid --port value\n")
                    }
                    port = parsed
                case "--interval":
                    i += 1
                    guard i < rest.count, let parsed = Int(rest[i]), parsed > 0 else {
                        return CLIOutput(exitCode: 1, stderr: "Invalid --interval value\n")
                    }
                    intervalSeconds = parsed
                case "--no-clipboard":
                    enableClipboard = false
                case "--retype":
                    enableRetype = true
                case "--prewarm":
                    prewarm = true
                case "--wiki":
                    enableWiki = true
                case "--print-only":
                    printOnly = true
                default:
                    return CLIOutput(exitCode: 1, stderr: "Unknown option: \(arg)\n")
                }
                i += 1
            }

            let options = LaunchAgentOptions(
                binaryPath: binaryPath,
                port: port,
                intervalSeconds: intervalSeconds,
                enableClipboard: enableClipboard,
                enableRetype: enableRetype,
                enableWiki: enableWiki,
                prewarm: prewarm
            )
            if printOnly {
                return CLIOutput(exitCode: 0, stdout: LaunchAgentManager.renderPlist(options: options) + "\n")
            }
            let message = try LaunchAgentManager.install(options: options)
            return CLIOutput(exitCode: 0, stdout: message + "\n")

        case "uninstall":
            let message = try LaunchAgentManager.uninstall()
            return CLIOutput(exitCode: 0, stdout: message + "\n")

        case "status":
            let message = try LaunchAgentManager.status()
            return CLIOutput(exitCode: 0, stdout: message + "\n")

        default:
            return CLIOutput(exitCode: 1, stderr: "Unknown service action: \(action) (expected install, uninstall, or status)\n")
        }
    }

    public static func helpText() -> String {
        """
        kotoeri-harness \(version) - macOS Japanese IME dictionary harness

        Usage:
          kotoeri-harness add <reading> <surface> [--pos 普通名詞] [--no-sync]
          kotoeri-harness list [--status pending|trial|approved|synced|rejected|all] [--json]
          kotoeri-harness approve <id|--all>
          kotoeri-harness remove <id> [--sync]
          kotoeri-harness ingest <file|-> [--provider auto|rule|gemini|ollama|openai|anthropic|apple] [--auto-approve|--auto-trial] [--wiki]
          kotoeri-harness sync [--dry-run] [--no-restart] [--prewarm] [--prewarm-all]
          kotoeri-harness reconcile [--ttl-days 14] [--sync]
          kotoeri-harness daemon [--port 48123] [--interval 300] [--no-clipboard] [--retype] [--prewarm] [--wiki] [--once]
          kotoeri-harness inspect-learning [--dir <path>] [--recent <N>] [--json]
          kotoeri-harness service <install|uninstall|status> [--binary <path>] [--port 48123] [--interval 300] [--no-clipboard] [--retype] [--prewarm] [--wiki] [--print-only]
          kotoeri-harness status
          kotoeri-harness doctor
          kotoeri-harness uninstall
        """
    }
}
