import Foundation

public struct DaemonBatchResult: Codable, Equatable, Sendable {
    public let processedEvents: Int
    public let addedCandidates: Int
    public let promotedTrials: Int
    public let rejectedTrials: Int
    public let synced: Bool

    public init(
        processedEvents: Int,
        addedCandidates: Int,
        promotedTrials: Int,
        rejectedTrials: Int,
        synced: Bool
    ) {
        self.processedEvents = processedEvents
        self.addedCandidates = addedCandidates
        self.promotedTrials = promotedTrials
        self.rejectedTrials = rejectedTrials
        self.synced = synced
    }
}

public final class DaemonBatchProcessor: @unchecked Sendable {
    private let database: HarnessDatabase
    private let backend: DictionarySyncBackend
    private let prewarmer: DictionaryPrewarmer
    private let learningDBReader: LearningDBReader
    private let config: HarnessConfig
    private let transport: HTTPTransport
    private let lock: NSRecursiveLock

    public init(
        database: HarnessDatabase,
        backend: DictionarySyncBackend,
        prewarmer: DictionaryPrewarmer = MecabraPrewarmer(),
        learningDBReader: LearningDBReader = SQLiteLearningDBReader(),
        config: HarnessConfig,
        transport: HTTPTransport = URLSessionHTTPTransport(),
        lock: NSRecursiveLock = NSRecursiveLock()
    ) {
        self.database = database
        self.backend = backend
        self.prewarmer = prewarmer
        self.learningDBReader = learningDBReader
        self.config = config
        self.transport = transport
        self.lock = lock
    }

    public func runOnce(
        providerOverride: LLMProvider? = nil,
        prewarm: Bool = false,
        enableWiki: Bool? = nil,
        ttlDays: Int = 14
    ) throws -> DaemonBatchResult {
        lock.lock()
        let events = try database.listUnprocessedEvents(limit: 50)
        lock.unlock()

        var addedCandidates = 0
        if !events.isEmpty {
            let combinedText = events.map(\.rawText).joined(separator: "\n\n")
            let extractor = TermExtractor(config: config, transport: transport)
            let candidates = try extractor.extract(
                from: combinedText,
                providerOverride: providerOverride,
                enableWikiOverride: enableWiki,
                database: database
            )

            let trialExpiry = HarnessDatabase.isoTimestamp(Date().addingTimeInterval(TimeInterval(ttlDays) * 86_400))

            lock.lock()
            for candidate in candidates {
                guard let validReading = try? CSVGenerator.validateReading(candidate.reading),
                      let validSurface = try? CSVGenerator.validateSurface(candidate.surface) else {
                    continue
                }
                let pos = PartOfSpeech.normalize(candidate.pos)
                let isHighConfidence = candidate.confidence >= 0.90
                let status: EntryStatus = isHighConfidence ? .approved : .trial
                let expiresAt: String? = isHighConfidence ? nil : trialExpiry

                _ = try database.upsertEntry(
                    reading: validReading,
                    surface: validSurface,
                    pos: pos,
                    route: .specialty,
                    status: status,
                    confidence: candidate.confidence,
                    expiresAt: expiresAt,
                    sourceKind: events.first?.sourceKind ?? .clipboard,
                    sourceDetail: "daemon-batch"
                )
                addedCandidates += 1
            }
            try database.markEventsProcessed(ids: events.map(\.id))
            lock.unlock()
        }

        lock.lock()
        let reconciler = LearningDBReconciler(reader: learningDBReader)
        let reconcileResult = try reconciler.reconcile(database: database, ttlDays: ttlDays)
        let rejectedCount = reconcileResult.rejectedExpiredIDs.count + reconcileResult.rejectedConflictedIDs.count
        let needsSync = addedCandidates > 0 || !reconcileResult.promotedIDs.isEmpty || rejectedCount > 0

        var didSync = false
        if needsSync {
            let orchestrator = SyncOrchestrator(database: database, backend: backend, prewarmer: prewarmer)
            _ = try orchestrator.syncSpecialty(dryRun: false, restartIME: true, prewarm: prewarm)
            didSync = true
        }
        lock.unlock()

        return DaemonBatchResult(
            processedEvents: events.count,
            addedCandidates: addedCandidates,
            promotedTrials: reconcileResult.promotedIDs.count,
            rejectedTrials: rejectedCount,
            synced: didSync
        )
    }
}

public final class DaemonRunner: @unchecked Sendable {
    private let database: HarnessDatabase
    private let backend: DictionarySyncBackend
    private let prewarmer: DictionaryPrewarmer
    private let learningDBReader: LearningDBReader
    private let config: HarnessConfig
    private let transport: HTTPTransport
    private let port: Int
    private let intervalSeconds: TimeInterval
    private let enableClipboard: Bool
    private let enableRetype: Bool
    private let prewarm: Bool
    private let enableWiki: Bool?
    private let dbLock = NSRecursiveLock()
    private let stopLock = NSLock()
    private var shouldStop = false

    public init(
        database: HarnessDatabase,
        backend: DictionarySyncBackend,
        prewarmer: DictionaryPrewarmer = MecabraPrewarmer(),
        learningDBReader: LearningDBReader = SQLiteLearningDBReader(),
        config: HarnessConfig,
        transport: HTTPTransport = URLSessionHTTPTransport(),
        port: Int = 48123,
        intervalSeconds: TimeInterval = 300,
        enableClipboard: Bool = true,
        enableRetype: Bool = false,
        prewarm: Bool = false,
        enableWiki: Bool? = nil
    ) {
        self.database = database
        self.backend = backend
        self.prewarmer = prewarmer
        self.learningDBReader = learningDBReader
        self.config = config
        self.transport = transport
        self.port = port
        self.intervalSeconds = intervalSeconds
        self.enableClipboard = enableClipboard
        self.enableRetype = enableRetype
        self.prewarm = prewarm
        self.enableWiki = enableWiki
    }

    public func runForever() throws {
        let handler = IngestHTTPHandler(database: database, lock: dbLock)
        let server = LocalIngestServer(port: port, handler: handler)
        try server.start()

        var clipboardWatcher: ClipboardWatcher?
        if enableClipboard {
            let db = database
            let lock = dbLock
            let watcher = ClipboardWatcher(pollInterval: 2.0) { snippet in
                lock.lock()
                _ = try? db.recordEventIfNew(sourceKind: .clipboard, rawText: snippet, processed: false)
                lock.unlock()
            }
            watcher.start()
            clipboardWatcher = watcher
        }

        var retypeObserver: RetypeObserver?
        if enableRetype {
            let db = database
            let lock = dbLock
            let observer = RetypeObserver { retype in
                lock.lock()
                if let reading = retype.inferredReading,
                   let validReading = try? CSVGenerator.validateReading(reading),
                   let validSurface = try? CSVGenerator.validateSurface(retype.after) {
                    let expiry = HarnessDatabase.isoTimestamp(Date().addingTimeInterval(14 * 86_400))
                    _ = try? db.upsertEntry(
                        reading: validReading,
                        surface: validSurface,
                        pos: .commonNoun,
                        route: .specialty,
                        status: .trial,
                        confidence: 0.88,
                        expiresAt: expiry,
                        sourceKind: .retype,
                        sourceDetail: "retyped from \(retype.before)"
                    )
                } else {
                    _ = try? db.recordEventIfNew(
                        sourceKind: .retype,
                        rawText: "\(retype.after)（訂正元: \(retype.before)）",
                        processed: false
                    )
                }
                lock.unlock()
            }
            if observer.start() {
                retypeObserver = observer
            }
        }

        let processor = DaemonBatchProcessor(
            database: database,
            backend: backend,
            prewarmer: prewarmer,
            learningDBReader: learningDBReader,
            config: config,
            transport: transport,
            lock: dbLock
        )

        defer {
            retypeObserver?.stop()
            clipboardWatcher?.stop()
            server.stop()
        }

        while !isStopped {
            _ = try? processor.runOnce(prewarm: prewarm, enableWiki: enableWiki)
            let sleepChunk: TimeInterval = 1.0
            var elapsed: TimeInterval = 0
            while elapsed < intervalSeconds && !isStopped {
                Thread.sleep(forTimeInterval: sleepChunk)
                elapsed += sleepChunk
            }
        }
    }

    public func stop() {
        stopLock.lock()
        shouldStop = true
        stopLock.unlock()
    }

    private var isStopped: Bool {
        stopLock.lock()
        defer { stopLock.unlock() }
        return shouldStop
    }
}
