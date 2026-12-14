import Foundation

public enum LLMProvider: String, Codable, CaseIterable, Sendable {
    case auto
    case rule
    case gemini
    case ollama
    case openai
    case anthropic
    case apple
}

public struct HarnessConfig: Codable, Equatable, Sendable {
    public var databasePath: String
    public var provider: LLMProvider
    public var model: String
    public var ollamaBaseURL: String
    public var geminiAPIKey: String?
    public var openAIAPIKey: String?
    public var anthropicAPIKey: String?
    public var enableWikipediaLookup: Bool

    public init(
        databasePath: String,
        provider: LLMProvider,
        model: String,
        ollamaBaseURL: String,
        geminiAPIKey: String? = nil,
        openAIAPIKey: String? = nil,
        anthropicAPIKey: String? = nil,
        enableWikipediaLookup: Bool = false
    ) {
        self.databasePath = databasePath
        self.provider = provider
        self.model = model
        self.ollamaBaseURL = ollamaBaseURL
        self.geminiAPIKey = geminiAPIKey
        self.openAIAPIKey = openAIAPIKey
        self.anthropicAPIKey = anthropicAPIKey
        self.enableWikipediaLookup = enableWikipediaLookup
    }

    public static func defaultDatabasePath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #if os(macOS)
        return "\(home)/Library/Application Support/kotoeri-harness/harness.db"
        #else
        return "\(home)/.local/share/kotoeri-harness/harness.db"
        #endif
    }

    public static func defaultConfigFilePath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.config/kotoeri-harness/config.json"
    }

    public static func defaultModel(for provider: LLMProvider) -> String {
        switch provider {
        case .auto:
            return "auto"
        case .rule:
            return "rule-based"
        case .gemini:
            return "gemini-2.5-flash"
        case .apple:
            return "apple-foundation-models"
        case .ollama:
            return "qwen2.5:7b"
        case .openai:
            return "gpt-4o-mini"
        case .anthropic:
            return "claude-3-5-haiku-latest"
        }
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        configPath: String = HarnessConfig.defaultConfigFilePath()
    ) -> HarnessConfig {
        var fileConfig: PartialFileConfig?
        if let data = FileManager.default.contents(atPath: configPath) {
            fileConfig = try? JSONDecoder().decode(PartialFileConfig.self, from: data)
        }

        let dbPath = nonEmpty(environment["KOTOERI_HARNESS_DB_PATH"])
            ?? nonEmpty(environment["IME_HARNESS_DB_PATH"])
            ?? nonEmpty(fileConfig?.databasePath)
            ?? defaultDatabasePath()

        let providerRaw = nonEmpty(environment["KOTOERI_HARNESS_PROVIDER"])
            ?? nonEmpty(environment["IME_HARNESS_PROVIDER"])
            ?? nonEmpty(fileConfig?.provider)
            ?? LLMProvider.auto.rawValue
        let provider = LLMProvider(rawValue: providerRaw.lowercased()) ?? .auto

        let model = nonEmpty(environment["KOTOERI_HARNESS_MODEL"])
            ?? nonEmpty(environment["IME_HARNESS_MODEL"])
            ?? nonEmpty(fileConfig?.model)
            ?? defaultModel(for: provider)

        let ollamaURL = nonEmpty(environment["KOTOERI_HARNESS_OLLAMA_URL"])
            ?? nonEmpty(environment["IME_HARNESS_OLLAMA_URL"])
            ?? nonEmpty(fileConfig?.ollamaBaseURL)
            ?? "http://127.0.0.1:11434"

        let geminiKey = nonEmpty(environment["GEMINI_API_KEY"])
            ?? nonEmpty(fileConfig?.geminiAPIKey)
        let openAIKey = nonEmpty(environment["OPENAI_API_KEY"])
            ?? nonEmpty(fileConfig?.openAIAPIKey)
        let anthropicKey = nonEmpty(environment["ANTHROPIC_API_KEY"])
            ?? nonEmpty(fileConfig?.anthropicAPIKey)

        let wikiEnv = (nonEmpty(environment["KOTOERI_HARNESS_WIKI"])
            ?? nonEmpty(environment["IME_HARNESS_WIKI"]))?.lowercased()
        let enableWiki: Bool
        if let wikiEnv {
            enableWiki = (wikiEnv == "1" || wikiEnv == "true" || wikiEnv == "yes")
        } else {
            enableWiki = fileConfig?.enableWikipediaLookup ?? false
        }

        return HarnessConfig(
            databasePath: expandTilde(dbPath),
            provider: provider,
            model: model,
            ollamaBaseURL: ollamaURL,
            geminiAPIKey: geminiKey,
            openAIAPIKey: openAIKey,
            anthropicAPIKey: anthropicKey,
            enableWikipediaLookup: enableWiki
        )
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func expandTilde(_ path: String) -> String {
        guard path.hasPrefix("~") else { return path }
        return (path as NSString).expandingTildeInPath
    }
}

private struct PartialFileConfig: Codable {
    let databasePath: String?
    let provider: String?
    let model: String?
    let ollamaBaseURL: String?
    let geminiAPIKey: String?
    let openAIAPIKey: String?
    let anthropicAPIKey: String?
    let enableWikipediaLookup: Bool?
}
