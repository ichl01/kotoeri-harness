import Foundation

public enum SpecialtySyncError: Error, LocalizedError, Equatable {
    case unsupportedPlatform
    case prefPaneNotFound(String)
    case prefPaneLoadFailed(String)
    case classNotFound(String)
    case dictionaryGenerationFailed(String)
    case emptyDictionaryNotSupported
    case processExecutionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "SpecialtyDictionarySyncer requires macOS."
        case .prefPaneNotFound(let path):
            return "Preferences.prefPane not found at \(path)"
        case .prefPaneLoadFailed(let path):
            return "Failed to load Preferences.prefPane at \(path)"
        case .classNotFound(let name):
            return "ObjC class not found in Preferences.prefPane: \(name)"
        case .dictionaryGenerationFailed(let detail):
            return "Failed to generate .dictionarydata: \(detail)"
        case .emptyDictionaryNotSupported:
            return "Cannot sync 0 valid entries. Use `uninstall` to remove the dictionary."
        case .processExecutionFailed(let detail):
            return "Failed to execute process: \(detail)"
        }
    }
}

public final class SpecialtyDictionarySyncer: DictionarySyncBackend, @unchecked Sendable {
    public static let dictionaryFilename = "kotoeri-harness.dictionarydata"
    public static let kotoeriDomain = "com.apple.inputmethod.Kotoeri"
    public static let specialtyDictionariesKey = "JIMPrefSpecialtyDictionariesKey"
    public static let prefPanePath = "/System/Library/Input Methods/JapaneseIM-RomajiTyping.app/Contents/PlugIns/JapaneseIM-RomajiTyping.appex/Contents/Resources/Preferences.prefPane"

    public init() {}

    public func sync(entries: [DictionaryEntry], dryRun: Bool, restartIME: Bool) throws -> SyncResult {
        let generated = CSVGenerator.generate(from: entries)
        if generated.includedCount == 0 && !dryRun {
            throw SpecialtySyncError.emptyDictionaryNotSupported
        }

        if dryRun {
            return SyncResult(
                route: .specialty,
                entryCount: generated.includedCount,
                skippedCount: generated.skippedEntries.count,
                dryRun: true,
                replacedExisting: false,
                restartedIME: false,
                outputPath: nil,
                csvPreview: generated.csv,
                message: "Dry run: \(generated.includedCount) entries ready (\(generated.skippedEntries.count) skipped)."
            )
        }

        #if os(macOS)
        return try syncOnMacOS(
            csv: generated.csv,
            includedCount: generated.includedCount,
            skippedCount: generated.skippedEntries.count,
            restartIME: restartIME
        )
        #else
        throw SpecialtySyncError.unsupportedPlatform
        #endif
    }

    public func restartIME() throws {
        #if os(macOS)
        try killJapaneseIM()
        #endif
    }

    public func uninstall() throws -> String {
        #if os(macOS)
        return try uninstallOnMacOS()
        #else
        throw SpecialtySyncError.unsupportedPlatform
        #endif
    }

    public func diagnose() -> DiagnosticReport {
        #if os(macOS)
        return diagnoseOnMacOS()
        #else
        return DiagnosticReport(checks: [
            DiagnosticCheck(
                name: "platform",
                passed: false,
                detail: "Running on non-macOS host. macOS-specific IME checks skipped."
            )
        ])
        #endif
    }

    #if os(macOS)
    private func loadPrefPaneBundle() throws -> Bundle {
        guard FileManager.default.fileExists(atPath: Self.prefPanePath) else {
            throw SpecialtySyncError.prefPaneNotFound(Self.prefPanePath)
        }
        guard let bundle = Bundle(path: Self.prefPanePath), bundle.load() else {
            throw SpecialtySyncError.prefPaneLoadFailed(Self.prefPanePath)
        }
        return bundle
    }

    private func resolveDictionaryDirectory() -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fallback = "\(home)/Library/Dictionaries/JapaneseInputMethod"
        if let prefsClass = NSClassFromString("JIMPreferences") as? NSObject.Type {
            let sel = NSSelectorFromString("defaultDictionaryPath")
            if prefsClass.responds(to: sel),
               let unmanaged = prefsClass.perform(sel),
               let path = unmanaged.takeUnretainedValue() as? String,
               !path.isEmpty {
                return path
            }
        }
        return fallback
    }

    private func syncOnMacOS(
        csv: String,
        includedCount: Int,
        skippedCount: Int,
        restartIME: Bool
    ) throws -> SyncResult {
        _ = try loadPrefPaneBundle()
        let dictDir = resolveDictionaryDirectory()
        try FileManager.default.createDirectory(atPath: dictDir, withIntermediateDirectories: true)

        // Write temporary source CSV named `kotoeri-harness.txt` so `.dictionarydata` takes the same base name.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kotoeri-harness-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sourceFileURL = tempDir.appendingPathComponent("kotoeri-harness.txt")
        try csv.write(to: sourceFileURL, atomically: true, encoding: .utf8)

        guard let managerClass = NSClassFromString("JIMPrivateSpecialtyDictionaryManager") as? NSObject.Type else {
            throw SpecialtySyncError.classNotFound("JIMPrivateSpecialtyDictionaryManager")
        }

        // Allocate and call -initWithDefaultDictionaryLocation:
        let initSel = NSSelectorFromString("initWithDefaultDictionaryLocation:")
        typealias InitFn = @convention(c) (AnyObject, Selector, NSString) -> AnyObject?
        let allocated = managerClass.perform(NSSelectorFromString("alloc")).takeUnretainedValue()
        let initImp = unsafeBitCast(allocated.method(for: initSel), to: InitFn.self)
        guard let manager = initImp(allocated, initSel, dictDir as NSString) else {
            throw SpecialtySyncError.dictionaryGenerationFailed("initWithDefaultDictionaryLocation returned nil")
        }

        // Call -dictionaryWithSourceText:replacedExistingOne:(BOOL *)
        let genSel = NSSelectorFromString("dictionaryWithSourceText:replacedExistingOne:")
        typealias DictFromSourceFn = @convention(c) (
            AnyObject, Selector, NSString, UnsafeMutablePointer<ObjCBool>
        ) -> AnyObject?

        var replaced = ObjCBool(false)
        let genImp = unsafeBitCast(manager.method(for: genSel), to: DictFromSourceFn.self)
        guard genImp(manager, genSel, sourceFileURL.path as NSString, &replaced) != nil else {
            throw SpecialtySyncError.dictionaryGenerationFailed("dictionaryWithSourceText returned nil")
        }

        let outputPath = (dictDir as NSString).appendingPathComponent(Self.dictionaryFilename)
        try mergeKotoeriSpecialtyPreference(addIfMissing: true)

        var didRestart = false
        if restartIME {
            try killJapaneseIM()
            didRestart = true
        }

        return SyncResult(
            route: .specialty,
            entryCount: includedCount,
            skippedCount: skippedCount,
            dryRun: false,
            replacedExisting: replaced.boolValue,
            restartedIME: didRestart,
            outputPath: outputPath,
            csvPreview: nil,
            message: "Synced \(includedCount) entries to \(outputPath)."
        )
    }

    private func mergeKotoeriSpecialtyPreference(addIfMissing: Bool) throws {
        let defaults = UserDefaults(suiteName: Self.kotoeriDomain)
        var current = defaults?.stringArray(forKey: Self.specialtyDictionariesKey) ?? []

        if addIfMissing {
            if !current.contains(Self.dictionaryFilename) {
                current.append(Self.dictionaryFilename)
            }
        } else {
            current.removeAll { $0 == Self.dictionaryFilename }
        }

        if let prefsClass = NSClassFromString("JIMPreferences") as? NSObject.Type {
            let sharedSel = NSSelectorFromString("sharedPreferences")
            if prefsClass.responds(to: sharedSel),
               let shared = prefsClass.perform(sharedSel)?.takeUnretainedValue() {
                let setSel = NSSelectorFromString("setObject:forKey:")
                typealias SetObjFn = @convention(c) (AnyObject, Selector, AnyObject, NSString) -> Void
                if shared.responds(to: setSel) {
                    let setImp = unsafeBitCast(shared.method(for: setSel), to: SetObjFn.self)
                    setImp(shared, setSel, current as NSArray, Self.specialtyDictionariesKey as NSString)
                }
                let syncSel = NSSelectorFromString("synchronize")
                if shared.responds(to: syncSel) {
                    _ = shared.perform(syncSel)
                }
            }
        } else {
            defaults?.set(current, forKey: Self.specialtyDictionariesKey)
            defaults?.synchronize()
        }

        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("JIMPreferencesDidChangeNotification"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    private func killJapaneseIM() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["-9", "JapaneseIM-RomajiTyping"]
        let errPipe = Pipe()
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        // Exit code 1 simply means no matching process was running; only treat other non-zero codes as errors.
        if process.terminationStatus != 0 && process.terminationStatus != 1 {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8) ?? "status \(process.terminationStatus)"
            throw SpecialtySyncError.processExecutionFailed(errText)
        }
    }

    private func uninstallOnMacOS() throws -> String {
        _ = try? loadPrefPaneBundle()
        try mergeKotoeriSpecialtyPreference(addIfMissing: false)
        let dictDir = resolveDictionaryDirectory()
        let targetPath = (dictDir as NSString).appendingPathComponent(Self.dictionaryFilename)
        var removedFile = false
        if FileManager.default.fileExists(atPath: targetPath) {
            try FileManager.default.removeItem(atPath: targetPath)
            removedFile = true
        }
        try? killJapaneseIM()
        return removedFile
            ? "Removed \(targetPath) and unregistered from \(Self.kotoeriDomain)."
            : "Unregistered from \(Self.kotoeriDomain) (dictionary file was not present)."
    }

    private func diagnoseOnMacOS() -> DiagnosticReport {
        var checks: [DiagnosticCheck] = []

        let prefExists = FileManager.default.fileExists(atPath: Self.prefPanePath)
        checks.append(DiagnosticCheck(
            name: "prefPane",
            passed: prefExists,
            detail: prefExists ? Self.prefPanePath : "Missing \(Self.prefPanePath)"
        ))

        let bundleLoaded = (try? loadPrefPaneBundle()) != nil
        checks.append(DiagnosticCheck(
            name: "prefPaneBundleLoad",
            passed: bundleLoaded,
            detail: bundleLoaded ? "Loaded JIMPrivateSpecialtyDictionaryManager" : "Failed to load Preferences.prefPane"
        ))

        let dictDir = resolveDictionaryDirectory()
        let dirExists = FileManager.default.fileExists(atPath: dictDir)
        checks.append(DiagnosticCheck(
            name: "dictionaryDirectory",
            passed: dirExists,
            detail: dirExists ? dictDir : "Directory does not exist yet: \(dictDir)"
        ))

        let dictPath = (dictDir as NSString).appendingPathComponent(Self.dictionaryFilename)
        let dictExists = FileManager.default.fileExists(atPath: dictPath)
        checks.append(DiagnosticCheck(
            name: "dictionaryFile",
            passed: dictExists,
            detail: dictExists ? dictPath : "Not generated yet: \(dictPath)"
        ))

        let currentList = UserDefaults(suiteName: Self.kotoeriDomain)?.stringArray(forKey: Self.specialtyDictionariesKey) ?? []
        let registered = currentList.contains(Self.dictionaryFilename)
        checks.append(DiagnosticCheck(
            name: "kotoeriRegistration",
            passed: registered,
            detail: registered ? "Registered in \(Self.specialtyDictionariesKey)" : "Not registered yet (current: \(currentList))"
        ))

        let rawAutocorrection = UserDefaults(suiteName: Self.kotoeriDomain)?.object(forKey: "JIMPrefAutocorrectionKey") as? Bool
        let autocorrectionEnabled = rawAutocorrection ?? true
        let autocorrectionDetail: String
        if let rawAutocorrection {
            autocorrectionDetail = rawAutocorrection
                ? "JIMPrefAutocorrectionKey is ON. Live conversion autocorrection may override custom/short readings before full input."
                : "JIMPrefAutocorrectionKey is OFF."
        } else {
            autocorrectionDetail = "JIMPrefAutocorrectionKey is unset (macOS default: ON). Live conversion autocorrection may override custom/short readings before full input."
        }
        checks.append(DiagnosticCheck(
            name: "autocorrection",
            passed: true,
            warning: autocorrectionEnabled,
            detail: autocorrectionDetail
        ))

        return DiagnosticReport(checks: checks)
    }
    #endif
}
