import Foundation

public protocol DictionarySyncBackend: Sendable {
    func sync(
        entries: [DictionaryEntry],
        dryRun: Bool,
        restartIME: Bool
    ) throws -> SyncResult

    func restartIME() throws

    func uninstall() throws -> String

    func diagnose() -> DiagnosticReport
}

public extension DictionarySyncBackend {
    func restartIME() throws {}
}
