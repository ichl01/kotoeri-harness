import Foundation

public struct PrewarmResult: Codable, Equatable, Sendable {
    public let attemptedCount: Int
    public let warmedCount: Int
    public let skipped: Bool
    public let message: String

    public init(
        attemptedCount: Int,
        warmedCount: Int,
        skipped: Bool,
        message: String
    ) {
        self.attemptedCount = attemptedCount
        self.warmedCount = warmedCount
        self.skipped = skipped
        self.message = message
    }
}

public protocol DictionaryPrewarmer: Sendable {
    func prewarm(entries: [DictionaryEntry], dictionaryPath: String?) throws -> PrewarmResult
}

public struct NoopPrewarmer: DictionaryPrewarmer {
    public init() {}

    public func prewarm(entries: [DictionaryEntry], dictionaryPath: String?) throws -> PrewarmResult {
        PrewarmResult(
            attemptedCount: entries.count,
            warmedCount: 0,
            skipped: true,
            message: "Prewarm skipped (no-op)."
        )
    }
}

public final class MecabraPrewarmer: DictionaryPrewarmer, @unchecked Sendable {
    public static let libmecabraPath = "/usr/lib/libmecabra.dylib"
    public static let requiredSymbols = [
        "MecabraCreateWithOptions",
        "MecabraAnalyzeString",
        "MecabraGetNextCandidate",
        "MecabraAcceptCandidate",
        "MecabraFlushDynamicData"
    ]

    public init() {}

    public func prewarm(entries: [DictionaryEntry], dictionaryPath: String?) throws -> PrewarmResult {
        guard !entries.isEmpty else {
            return PrewarmResult(
                attemptedCount: 0,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped (no new entries)."
            )
        }

        #if os(macOS)
        return prewarmOnMacOS(entries: entries, dictionaryPath: dictionaryPath)
        #else
        return PrewarmResult(
            attemptedCount: entries.count,
            warmedCount: 0,
            skipped: true,
            message: "Prewarm skipped on non-macOS host."
        )
        #endif
    }

    #if os(macOS)
    private func prewarmOnMacOS(entries: [DictionaryEntry], dictionaryPath: String?) -> PrewarmResult {
        guard let handle = dlopen(Self.libmecabraPath, RTLD_NOW) else {
            return PrewarmResult(
                attemptedCount: entries.count,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped: failed to load \(Self.libmecabraPath)."
            )
        }
        defer { dlclose(handle) }

        let missing = Self.requiredSymbols.filter { symbol in
            dlsym(handle, symbol) == nil
        }
        if !missing.isEmpty {
            return PrewarmResult(
                attemptedCount: entries.count,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped: missing symbols (\(missing.joined(separator: ", ")))."
            )
        }

        // Symbols verified; actual MecabraCreateWithOptions option keys will be wired after Mac PoC confirmation.
        return PrewarmResult(
            attemptedCount: entries.count,
            warmedCount: 0,
            skipped: true,
            message: "Prewarm scaffold ready (\(entries.count) entries queued, pending Mac PoC option keys)."
        )
    }
    #endif
}
