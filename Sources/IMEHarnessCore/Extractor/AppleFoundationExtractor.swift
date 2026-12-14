import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct AppleFoundationExtractor: Sendable {
    public init() {}

    public static func isAvailable() -> Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    public func extract(from text: String) throws -> [ExtractedCandidate] {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            guard SystemLanguageModel.default.isAvailable else {
                throw ExtractorError.providerUnavailable("Apple FoundationModels is not available on this Mac.")
            }
            return try runSessionSynchronously(text: text)
        }
        #endif
        throw ExtractorError.providerUnavailable("Apple FoundationModels requires macOS 26.0 or later.")
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private final class ResultBox: @unchecked Sendable {
        var candidates: [ExtractedCandidate]?
        var error: Error?
    }

    @available(macOS 26.0, *)
    private func runSessionSynchronously(text: String) throws -> [ExtractedCandidate] {
        let semaphore = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let prompt = PromptTemplates.userPrompt(for: text)

        Task {
            do {
                let session = LanguageModelSession(instructions: PromptTemplates.systemPrompt)
                let response = try await session.respond(to: prompt)
                box.candidates = try TermExtractor.parseCandidatesJSON(from: response.content)
            } catch {
                box.error = error
            }
            semaphore.signal()
        }
        semaphore.wait()

        if let error = box.error {
            throw error
        }
        return box.candidates ?? []
    }
    #endif
}
