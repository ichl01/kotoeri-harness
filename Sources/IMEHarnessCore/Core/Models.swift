import Foundation

public enum PartOfSpeech: String, Codable, CaseIterable, Sendable {
    case commonNoun = "普通名詞"
    case sahenNoun = "サ変名詞"
    case personName = "人名"
    case placeName = "地名"
    case organizationName = "組織名"
    case adjective = "形容詞"
    case adverb = "副詞"
    case suffix = "接尾語"
    case verb = "動詞"
    case noPOS = "無品詞"

    /// Normalize raw Japanese or English part-of-speech labels into official macOS specialty dictionary tags.
    public static func normalize(_ raw: String?) -> PartOfSpeech {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .commonNoun
        }
        if let exact = PartOfSpeech(rawValue: raw) {
            return exact
        }
        switch raw.lowercased() {
        case "固有名詞", "proper noun", "proper_noun", "common noun", "common_noun", "noun", "名詞":
            return .commonNoun
        case "サ変", "sahen", "sahen noun", "sahen_noun":
            return .sahenNoun
        case "人名", "person", "person name", "person_name", "姓", "名":
            return .personName
        case "地名", "place", "place name", "place_name", "location":
            return .placeName
        case "組織", "組織名", "organization", "org":
            return .organizationName
        case "形容詞", "adjective", "adj":
            return .adjective
        case "副詞", "adverb", "adv":
            return .adverb
        case "接尾語", "接尾辞", "suffix":
            return .suffix
        case "動詞", "verb":
            return .verb
        case "無品詞", "none", "no pos", "other":
            return .noPOS
        default:
            return .commonNoun
        }
    }
}

public enum SyncRoute: String, Codable, CaseIterable, Sendable {
    case specialty = "specialty"
    case textReplacement = "text_replacement"
}

public enum EntryStatus: String, Codable, CaseIterable, Sendable {
    case pending
    case trial
    case approved
    case synced
    case rejected
}

public enum SourceKind: String, Codable, CaseIterable, Sendable {
    case manual
    case file
    case clipboard
    case browser
    case retype
}

public struct DictionaryEntry: Codable, Equatable, Sendable {
    public let id: Int64
    public let reading: String
    public let surface: String
    public let pos: PartOfSpeech
    public let route: SyncRoute
    public let status: EntryStatus
    public let confidence: Double?
    public let hitCount: Int
    public let expiresAt: String?
    public let sourceKind: SourceKind?
    public let sourceDetail: String?
    public let createdAt: String
    public let updatedAt: String

    public init(
        id: Int64,
        reading: String,
        surface: String,
        pos: PartOfSpeech,
        route: SyncRoute,
        status: EntryStatus,
        confidence: Double?,
        hitCount: Int,
        expiresAt: String?,
        sourceKind: SourceKind?,
        sourceDetail: String?,
        createdAt: String,
        updatedAt: String
    ) {
        self.id = id
        self.reading = reading
        self.surface = surface
        self.pos = pos
        self.route = route
        self.status = status
        self.confidence = confidence
        self.hitCount = hitCount
        self.expiresAt = expiresAt
        self.sourceKind = sourceKind
        self.sourceDetail = sourceDetail
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct IngestEvent: Codable, Equatable, Sendable {
    public let id: Int64
    public let sourceKind: SourceKind
    public let contentHash: String
    public let rawText: String
    public let processed: Bool
    public let createdAt: String
}

public struct SyncRecord: Codable, Equatable, Sendable {
    public let id: Int64
    public let route: SyncRoute
    public let entryCount: Int
    public let success: Bool
    public let message: String
    public let createdAt: String
}

public struct ExtractedCandidate: Codable, Equatable, Sendable {
    public let reading: String
    public let surface: String
    public let pos: String
    public let confidence: Double

    public init(reading: String, surface: String, pos: String, confidence: Double) {
        self.reading = reading
        self.surface = surface
        self.pos = pos
        self.confidence = confidence
    }
}

public struct SyncResult: Codable, Equatable, Sendable {
    public let route: SyncRoute
    public let entryCount: Int
    public let skippedCount: Int
    public let dryRun: Bool
    public let replacedExisting: Bool
    public let restartedIME: Bool
    public let outputPath: String?
    public let csvPreview: String?
    public let message: String
    public let prewarmResult: PrewarmResult?

    public init(
        route: SyncRoute,
        entryCount: Int,
        skippedCount: Int,
        dryRun: Bool,
        replacedExisting: Bool,
        restartedIME: Bool,
        outputPath: String?,
        csvPreview: String?,
        message: String,
        prewarmResult: PrewarmResult? = nil
    ) {
        self.route = route
        self.entryCount = entryCount
        self.skippedCount = skippedCount
        self.dryRun = dryRun
        self.replacedExisting = replacedExisting
        self.restartedIME = restartedIME
        self.outputPath = outputPath
        self.csvPreview = csvPreview
        self.message = message
        self.prewarmResult = prewarmResult
    }
}

public struct DiagnosticReport: Codable, Equatable, Sendable {
    public let checks: [DiagnosticCheck]
    public var allPassed: Bool {
        checks.allSatisfy { $0.passed }
    }

    public init(checks: [DiagnosticCheck]) {
        self.checks = checks
    }
}

public struct DiagnosticCheck: Codable, Equatable, Sendable {
    public let name: String
    public let passed: Bool
    public let warning: Bool
    public let detail: String

    public init(name: String, passed: Bool, warning: Bool = false, detail: String) {
        self.name = name
        self.passed = passed
        self.warning = warning
        self.detail = detail
    }
}
