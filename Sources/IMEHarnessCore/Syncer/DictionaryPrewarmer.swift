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
        "MecabraSpecialtyDictionaryCreateWithData",
        "MecabraAddSpecialtyDictionary",
        "MecabraAnalyzeString",
        "MecabraGetNextCandidate",
        "MecabraCandidateGetSurface",
        "MecabraAcceptCandidate",
        "MecabraFlushDynamicData",
        "MecabraRelease"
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
    private typealias MecabraCreateWithOptionsFn = @convention(c) (Int32, CFURL?, CFDictionary?) -> UnsafeMutableRawPointer?
    private typealias MecabraSpecialtyDictionaryCreateWithDataFn = @convention(c) (Int32, CFData, CFDictionary?) -> UnsafeMutableRawPointer?
    private typealias MecabraAddSpecialtyDictionaryFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> Void
    private typealias MecabraAnalyzeStringFn = @convention(c) (UnsafeMutableRawPointer, CFString, Int32) -> UInt8
    private typealias MecabraGetNextCandidateFn = @convention(c) (UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
    private typealias MecabraCandidateGetSurfaceFn = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFString>?
    private typealias MecabraAcceptCandidateFn = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Void
    private typealias MecabraFlushDynamicDataFn = @convention(c) (UnsafeMutableRawPointer) -> Void
    private typealias MecabraReleaseFn = @convention(c) (UnsafeMutableRawPointer) -> Void

    private func prewarmOnMacOS(entries: [DictionaryEntry], dictionaryPath: String?) -> PrewarmResult {
        guard let dictionaryPath, !dictionaryPath.isEmpty else {
            return PrewarmResult(
                attemptedCount: entries.count,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped: missing .dictionarydata path."
            )
        }

        let plistData: Data
        do {
            plistData = try Data(contentsOf: URL(fileURLWithPath: dictionaryPath))
        } catch {
            return PrewarmResult(
                attemptedCount: entries.count,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped: failed to read \(dictionaryPath) (\(error.localizedDescription))."
            )
        }

        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let binaryData = plist["data"] as? Data else {
            return PrewarmResult(
                attemptedCount: entries.count,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped: invalid .dictionarydata plist format."
            )
        }

        guard let handle = dlopen(Self.libmecabraPath, RTLD_NOW) else {
            return PrewarmResult(
                attemptedCount: entries.count,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped: failed to load \(Self.libmecabraPath)."
            )
        }
        defer { dlclose(handle) }

        func loadSymbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let ptr = dlsym(handle, name) else { return nil }
            return unsafeBitCast(ptr, to: T.self)
        }

        guard
            let createWithOptions = loadSymbol("MecabraCreateWithOptions", as: MecabraCreateWithOptionsFn.self),
            let createSpecDict = loadSymbol("MecabraSpecialtyDictionaryCreateWithData", as: MecabraSpecialtyDictionaryCreateWithDataFn.self),
            let addSpecDict = loadSymbol("MecabraAddSpecialtyDictionary", as: MecabraAddSpecialtyDictionaryFn.self),
            let analyzeString = loadSymbol("MecabraAnalyzeString", as: MecabraAnalyzeStringFn.self),
            let getNextCandidate = loadSymbol("MecabraGetNextCandidate", as: MecabraGetNextCandidateFn.self),
            let candidateGetSurface = loadSymbol("MecabraCandidateGetSurface", as: MecabraCandidateGetSurfaceFn.self),
            let acceptCandidate = loadSymbol("MecabraAcceptCandidate", as: MecabraAcceptCandidateFn.self),
            let flushDynamicData = loadSymbol("MecabraFlushDynamicData", as: MecabraFlushDynamicDataFn.self),
            let releaseMecabra = loadSymbol("MecabraRelease", as: MecabraReleaseFn.self)
        else {
            return PrewarmResult(
                attemptedCount: entries.count,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped: required libmecabra symbols were not found."
            )
        }

        let learningDirURL = URL(fileURLWithPath: dictionaryPath).deletingLastPathComponent()
        let options = ["dynamicLMEnabled": true] as CFDictionary
        guard let mecabra = createWithOptions(1, learningDirURL as CFURL, options) else {
            return PrewarmResult(
                attemptedCount: entries.count,
                warmedCount: 0,
                skipped: true,
                message: "Prewarm skipped: MecabraCreateWithOptions returned nil."
            )
        }
        defer { releaseMecabra(mecabra) }

        if let specDict = createSpecDict(0, binaryData as CFData, nil) {
            addSpecDict(mecabra, specDict)
        }

        var warmedCount = 0
        for entry in entries {
            // Option 1 (regular conversion) is required so accepted candidates persist to DynamicPhraseLexicon_ja_JP.db.
            let analyzed = analyzeString(mecabra, entry.reading as CFString, 1)
            guard analyzed != 0 else { continue }

            while let cand = getNextCandidate(mecabra) {
                if let surface = candidateGetSurface(cand)?.takeUnretainedValue() as String?,
                   surface == entry.surface {
                    acceptCandidate(mecabra, cand, nil)
                    warmedCount += 1
                    break
                }
            }
        }

        flushDynamicData(mecabra)

        return PrewarmResult(
            attemptedCount: entries.count,
            warmedCount: warmedCount,
            skipped: false,
            message: "Prewarmed \(warmedCount)/\(entries.count) entries via libmecabra."
        )
    }
    #endif
}
