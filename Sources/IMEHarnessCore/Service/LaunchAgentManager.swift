import Foundation

public struct LaunchAgentOptions: Equatable, Sendable {
    public var binaryPath: String
    public var port: Int
    public var intervalSeconds: Int
    public var enableClipboard: Bool
    public var enableRetype: Bool
    public var enableWiki: Bool
    public var prewarm: Bool

    public init(
        binaryPath: String,
        port: Int = 48123,
        intervalSeconds: Int = 300,
        enableClipboard: Bool = true,
        enableRetype: Bool = false,
        enableWiki: Bool = false,
        prewarm: Bool = false
    ) {
        self.binaryPath = binaryPath
        self.port = port
        self.intervalSeconds = intervalSeconds
        self.enableClipboard = enableClipboard
        self.enableRetype = enableRetype
        self.enableWiki = enableWiki
        self.prewarm = prewarm
    }
}

public enum LaunchAgentError: Error, LocalizedError, Equatable {
    case unsupportedPlatform
    case launchctlFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "launchd service management requires macOS."
        case .launchctlFailed(let detail):
            return "launchctl failed: \(detail)"
        }
    }
}

public enum LaunchAgentManager {
    public static let label = "dev.kotoeri-harness.daemon"

    public static func defaultPlistPath() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/LaunchAgents/\(label).plist"
    }

    public static func defaultLogDirectory() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Logs/kotoeri-harness"
    }

    public static func buildProgramArguments(options: LaunchAgentOptions) -> [String] {
        var args = [
            options.binaryPath,
            "daemon",
            "--port", String(options.port),
            "--interval", String(options.intervalSeconds)
        ]
        if !options.enableClipboard {
            args.append("--no-clipboard")
        }
        if options.enableRetype {
            args.append("--retype")
        }
        if options.prewarm {
            args.append("--prewarm")
        }
        if options.enableWiki {
            args.append("--wiki")
        }
        return args
    }

    public static func renderPlist(
        options: LaunchAgentOptions,
        logDirectory: String = LaunchAgentManager.defaultLogDirectory()
    ) -> String {
        let args = buildProgramArguments(options: options)
        let argLines = args.map { "        <string>\(xmlEscape($0))</string>" }.joined(separator: "\n")
        let stdoutPath = (logDirectory as NSString).appendingPathComponent("daemon.out.log")
        let stderrPath = (logDirectory as NSString).appendingPathComponent("daemon.err.log")

        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(xmlEscape(label))</string>
            <key>ProgramArguments</key>
            <array>
        \(argLines)
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <true/>
            <key>StandardOutPath</key>
            <string>\(xmlEscape(stdoutPath))</string>
            <key>StandardErrorPath</key>
            <string>\(xmlEscape(stderrPath))</string>
        </dict>
        </plist>
        """
    }

    public static func install(options: LaunchAgentOptions) throws -> String {
        #if os(macOS)
        let plistPath = defaultPlistPath()
        let logDir = defaultLogDirectory()
        try FileManager.default.createDirectory(
            atPath: (plistPath as NSString).deletingLastPathComponent,
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)

        let plistContent = renderPlist(options: options, logDirectory: logDir)
        try plistContent.write(toFile: plistPath, atomically: true, encoding: .utf8)

        let domain = "gui/\(getuid())"
        _ = try? runLaunchctl(["bootout", "\(domain)/\(label)"])
        try runLaunchctl(["bootstrap", domain, plistPath])
        return "Installed and started LaunchAgent at \(plistPath)."
        #else
        throw LaunchAgentError.unsupportedPlatform
        #endif
    }

    public static func uninstall() throws -> String {
        #if os(macOS)
        let plistPath = defaultPlistPath()
        let domain = "gui/\(getuid())"
        _ = try? runLaunchctl(["bootout", "\(domain)/\(label)"])
        if FileManager.default.fileExists(atPath: plistPath) {
            try FileManager.default.removeItem(atPath: plistPath)
            return "Stopped and removed \(plistPath)."
        }
        return "Stopped LaunchAgent (plist was not present at \(plistPath))."
        #else
        throw LaunchAgentError.unsupportedPlatform
        #endif
    }

    public static func status() throws -> String {
        #if os(macOS)
        let plistPath = defaultPlistPath()
        let exists = FileManager.default.fileExists(atPath: plistPath)
        let domain = "gui/\(getuid())"
        let output = try? runLaunchctl(["print", "\(domain)/\(label)"])
        let loaded = output != nil
        return "Plist: \(exists ? plistPath : "not installed")\nLaunchd state: \(loaded ? "loaded" : "not loaded")"
        #else
        throw LaunchAgentError.unsupportedPlatform
        #endif
    }

    #if os(macOS)
    @discardableResult
    private static func runLaunchctl(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        let outText = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if process.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw LaunchAgentError.launchctlFailed(errText.isEmpty ? "exit \(process.terminationStatus)" : errText)
        }
        return outText
    }
    #endif

    private static func xmlEscape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
