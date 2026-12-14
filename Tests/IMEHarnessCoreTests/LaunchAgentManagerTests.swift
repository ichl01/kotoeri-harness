import Foundation
import Testing
@testable import IMEHarnessCore

private final class LaunchAgentDummyBackend: DictionarySyncBackend, @unchecked Sendable {
    func sync(entries: [DictionaryEntry], dryRun: Bool, restartIME: Bool) throws -> SyncResult {
        SyncResult(
            route: .specialty,
            entryCount: entries.count,
            skippedCount: 0,
            dryRun: dryRun,
            replacedExisting: false,
            restartedIME: false,
            outputPath: nil,
            csvPreview: nil,
            message: "ok"
        )
    }
    func uninstall() throws -> String { "ok" }
    func diagnose() -> DiagnosticReport { DiagnosticReport(checks: []) }
}

@Suite("LaunchAgentManager")
struct LaunchAgentManagerTests {
    @Test("renderPlist builds valid LaunchAgent XML with requested flags")
    func renderPlistContainsExpectedArguments() {
        let options = LaunchAgentOptions(
            binaryPath: "/usr/local/bin/kotoeri-harness",
            port: 48123,
            intervalSeconds: 300,
            enableClipboard: false,
            enableRetype: true,
            enableWiki: true,
            prewarm: true
        )
        let plist = LaunchAgentManager.renderPlist(options: options, logDirectory: "/tmp/kotoeri-logs")

        #expect(plist.contains("<string>dev.kotoeri-harness.daemon</string>"))
        #expect(plist.contains("<string>/usr/local/bin/kotoeri-harness</string>"))
        #expect(plist.contains("<string>--no-clipboard</string>"))
        #expect(plist.contains("<string>--retype</string>"))
        #expect(plist.contains("<string>--prewarm</string>"))
        #expect(plist.contains("<string>--wiki</string>"))
        #expect(plist.contains("<string>/tmp/kotoeri-logs/daemon.out.log</string>"))
        #expect(plist.contains("<key>KeepAlive</key>"))
    }

    @Test("CLI service install --print-only outputs plist on any platform")
    func cliServiceInstallPrintOnly() throws {
        let db = try HarnessDatabase(path: ":memory:")
        let config = HarnessConfig(
            databasePath: ":memory:",
            provider: .auto,
            model: "auto",
            ollamaBaseURL: "http://127.0.0.1:11434"
        )
        let app = CLIApp(database: db, backend: LaunchAgentDummyBackend(), config: config)

        let out = app.run(arguments: [
            "kotoeri-harness", "service", "install",
            "--binary", "/opt/homebrew/bin/kotoeri-harness",
            "--wiki", "--prewarm", "--retype", "--print-only"
        ])
        #expect(out.exitCode == 0)
        #expect(out.stdout.contains("<string>/opt/homebrew/bin/kotoeri-harness</string>"))
        #expect(out.stdout.contains("<string>--wiki</string>"))
        #expect(out.stdout.contains("<string>--prewarm</string>"))
        #expect(out.stdout.contains("<string>--retype</string>"))
    }
}
