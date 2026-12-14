import Foundation
#if os(macOS)
import ApplicationServices
#endif

public struct RetypeEvent: Codable, Equatable, Sendable {
    public let before: String
    public let after: String
    public let inferredReading: String?
    public let timestamp: Date

    public init(before: String, after: String, inferredReading: String? = nil, timestamp: Date) {
        self.before = before
        self.after = after
        self.inferredReading = inferredReading
        self.timestamp = timestamp
    }
}

public final class RetypeDetector: @unchecked Sendable {
    private let lock = NSLock()
    private var previousSnapshot: String = ""
    private var lastCommitted: (text: String, at: Date)?
    private var pendingBefore: (text: String, at: Date)?
    private var romajiBuffer: String = ""

    public init() {}

    public func recordTypedCharacter(_ ch: Character, at timestamp: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }

        guard let pending = pendingBefore else { return }
        if timestamp.timeIntervalSince(pending.at) > 15.0 {
            pendingBefore = nil
            romajiBuffer = ""
            return
        }
        guard romajiBuffer.count < 64 else { return }
        let lower = Character(ch.lowercased())
        if (lower >= "a" && lower <= "z") || lower == "-" || lower == "'" {
            romajiBuffer.append(lower)
        }
    }

    public func recordBackspace(at timestamp: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }

        if pendingBefore != nil && !romajiBuffer.isEmpty {
            romajiBuffer.removeLast()
            return
        }

        guard let committed = lastCommitted else { return }
        if timestamp.timeIntervalSince(committed.at) <= 5.0 {
            pendingBefore = (committed.text, timestamp)
            romajiBuffer = ""
        }
    }

    public func recordSnapshot(_ surroundingText: String, at timestamp: Date = Date()) -> RetypeEvent? {
        lock.lock()
        defer { lock.unlock() }

        let prev = previousSnapshot
        previousSnapshot = surroundingText

        // 1. If we are waiting for a replacement after backspace
        if let pending = pendingBefore {
            if timestamp.timeIntervalSince(pending.at) > 15.0 {
                pendingBefore = nil
                romajiBuffer = ""
            } else if surroundingText.count > prev.count,
                      let appended = extractAppendedTail(previous: prev, current: surroundingText),
                      appended.count >= 2 && appended.count <= 24,
                      appended != pending.text,
                      ClipboardFilter.shouldAccept(appended) != nil {
                let reading = RomajiConverter.toHiragana(romajiBuffer)
                pendingBefore = nil
                romajiBuffer = ""
                lastCommitted = (appended, timestamp)
                return RetypeEvent(
                    before: pending.text,
                    after: appended,
                    inferredReading: reading,
                    timestamp: timestamp
                )
            }
        }

        // 2. Detect newly committed tail chunk (2..20 chars)
        if surroundingText.count > prev.count,
           let appended = extractAppendedTail(previous: prev, current: surroundingText),
           appended.count >= 2 && appended.count <= 20 {
            lastCommitted = (appended, timestamp)
        } else if let committed = lastCommitted,
                  surroundingText.count < prev.count,
                  !surroundingText.hasSuffix(committed.text),
                  timestamp.timeIntervalSince(committed.at) <= 5.0 {
            // Snapshot shrank shortly after commit -> treat as deletion even if backspace wasn't seen yet
            pendingBefore = (committed.text, timestamp)
            romajiBuffer = ""
            lastCommitted = nil
        }

        return nil
    }

    private func extractAppendedTail(previous: String, current: String) -> String? {
        let deltaCount = current.count - previous.count
        guard deltaCount > 0 else { return nil }
        let suffix = String(current.suffix(deltaCount)).trimmingCharacters(in: .whitespacesAndNewlines)
        return suffix.isEmpty ? nil : suffix
    }
}

public final class RetypeObserver: @unchecked Sendable {
    private let detector = RetypeDetector()
    private let onRetype: @Sendable (RetypeEvent) -> Void
    private let stateLock = NSLock()
    private var running = false
    #if os(macOS)
    private var runLoop: CFRunLoop?
    private var eventTap: CFMachPort?
    private var thread: Thread?
    #endif

    public init(onRetype: @escaping @Sendable (RetypeEvent) -> Void) {
        self.onRetype = onRetype
    }

    @discardableResult
    public func start() -> Bool {
        #if os(macOS)
        guard AXIsProcessTrusted() else {
            return false
        }
        stateLock.lock()
        guard !running else {
            stateLock.unlock()
            return true
        }
        running = true
        stateLock.unlock()

        let observerPtr = Unmanaged.passUnretained(self).toOpaque()
        let eventMask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                if type == .keyDown, let refcon {
                    let observer = Unmanaged<RetypeObserver>.fromOpaque(refcon).takeUnretainedValue()
                    observer.handleKeyDown(event: event)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: observerPtr
        ) else {
            stateLock.lock()
            running = false
            stateLock.unlock()
            return false
        }

        let worker = Thread { [weak self] in
            guard let self else { return }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            let loop = CFRunLoopGetCurrent()
            self.stateLock.lock()
            self.eventTap = tap
            self.runLoop = loop
            self.stateLock.unlock()

            CFRunLoopAddSource(loop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        worker.name = "kotoeri-harness.retype-observer"
        stateLock.lock()
        self.thread = worker
        stateLock.unlock()
        worker.start()
        return true
        #else
        return false
        #endif
    }

    public func stop() {
        stateLock.lock()
        running = false
        #if os(macOS)
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let loop = runLoop {
            CFRunLoopStop(loop)
        }
        eventTap = nil
        runLoop = nil
        thread = nil
        #endif
        stateLock.unlock()
    }

    #if os(macOS)
    private func handleKeyDown(event: CGEvent) {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // Backspace (51), Return (36), Space (49)
        if keyCode == 51 {
            detector.recordBackspace()
        } else if !event.flags.contains(.maskCommand) && !event.flags.contains(.maskControl) {
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
            if length == 1, let scalar = UnicodeScalar(chars[0]) {
                detector.recordTypedCharacter(Character(scalar))
            }
        }

        guard keyCode == 51 || keyCode == 36 || keyCode == 49 else {
            return
        }
        if let surrounding = readFocusedTextBeforeCaret() {
            if let event = detector.recordSnapshot(surrounding) {
                onRetype(event)
            }
        }
    }

    private func readFocusedTextBeforeCaret() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef else {
            return nil
        }
        let element = focusedRef as! AXUIElement

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef else {
            return nil
        }
        var cfRange = CFRange(location: 0, length: 0)
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &cfRange),
              cfRange.location > 0 else {
            return nil
        }

        let start = max(0, cfRange.location - 40)
        let length = cfRange.location - start
        var queryRange = CFRange(location: start, length: length)
        guard let queryRangeValue = AXValueCreate(.cfRange, &queryRange) else {
            return nil
        }

        var strRef: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            queryRangeValue,
            &strRef
        )
        if status == .success, let str = strRef as? String {
            return str
        }
        return nil
    }
    #endif
}
