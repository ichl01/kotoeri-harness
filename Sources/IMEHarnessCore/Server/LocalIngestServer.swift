import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct IngestHTTPRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    public let body: Data

    public init(method: String, path: String, body: Data = Data()) {
        self.method = method
        self.path = path
        self.body = body
    }
}

public struct IngestHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let statusText: String
    public let body: Data

    public init(statusCode: Int, statusText: String, body: Data) {
        self.statusCode = statusCode
        self.statusText = statusText
        self.body = body
    }

    public static func json(statusCode: Int, statusText: String, object: [String: Any]) -> IngestHTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return IngestHTTPResponse(statusCode: statusCode, statusText: statusText, body: data)
    }
}

public final class IngestHTTPHandler: @unchecked Sendable {
    private let database: HarnessDatabase
    private let lock: NSRecursiveLock

    public init(database: HarnessDatabase, lock: NSRecursiveLock = NSRecursiveLock()) {
        self.database = database
        self.lock = lock
    }

    public func handle(_ request: IngestHTTPRequest) -> IngestHTTPResponse {
        let method = request.method.uppercased()
        let path = request.path.split(separator: "?").first.map(String.init) ?? request.path

        if method == "OPTIONS" {
            return IngestHTTPResponse(statusCode: 204, statusText: "No Content", body: Data())
        }

        if method == "GET" && path == "/health" {
            return .json(statusCode: 200, statusText: "OK", object: [
                "status": "ok",
                "version": CLIApp.version
            ])
        }

        if method == "POST" && path == "/ingest" {
            guard let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let rawText = json["text"] as? String else {
                return .json(statusCode: 400, statusText: "Bad Request", object: [
                    "error": "Expected JSON object with string field 'text'."
                ])
            }

            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .json(statusCode: 400, statusText: "Bad Request", object: [
                    "error": "Field 'text' cannot be empty."
                ])
            }

            let sourceRaw = (json["source"] as? String)?.lowercased() ?? SourceKind.browser.rawValue
            let sourceKind = SourceKind(rawValue: sourceRaw) ?? .browser

            do {
                lock.lock()
                defer { lock.unlock() }
                let recorded = try database.recordEventIfNew(
                    sourceKind: sourceKind,
                    rawText: trimmed,
                    processed: false
                )
                return .json(statusCode: 200, statusText: "OK", object: [
                    "accepted": true,
                    "duplicate": !recorded.inserted
                ])
            } catch {
                return .json(statusCode: 500, statusText: "Internal Server Error", object: [
                    "error": error.localizedDescription
                ])
            }
        }

        return .json(statusCode: 404, statusText: "Not Found", object: [
            "error": "Not found"
        ])
    }
}

public enum LocalIngestServerError: Error, LocalizedError {
    case socketCreateFailed(Int32)
    case bindFailed(Int32, Int)
    case listenFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .socketCreateFailed(let code):
            return "Failed to create socket (errno=\(code))"
        case .bindFailed(let code, let port):
            return "Failed to bind 127.0.0.1:\(port) (errno=\(code))"
        case .listenFailed(let code):
            return "Failed to listen on socket (errno=\(code))"
        }
    }
}

public final class LocalIngestServer: @unchecked Sendable {
    public let port: Int
    private let handler: IngestHTTPHandler
    private let stateLock = NSLock()
    private var serverFD: Int32 = -1
    private var running = false
    private var acceptThread: Thread?

    public init(port: Int = 48123, handler: IngestHTTPHandler) {
        self.port = port
        self.handler = handler
    }

    public func start() throws {
        stateLock.lock()
        guard !running else {
            stateLock.unlock()
            return
        }

        #if canImport(Darwin)
        let sockType = SOCK_STREAM
        #else
        let sockType = Int32(SOCK_STREAM.rawValue)
        #endif

        let fd = socket(AF_INET, sockType, 0)
        guard fd >= 0 else {
            stateLock.unlock()
            throw LocalIngestServerError.socketCreateFailed(errno)
        }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            stateLock.unlock()
            throw LocalIngestServerError.bindFailed(err, port)
        }

        guard listen(fd, 16) == 0 else {
            let err = errno
            close(fd)
            stateLock.unlock()
            throw LocalIngestServerError.listenFailed(err)
        }

        self.serverFD = fd
        self.running = true
        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "kotoeri-harness.local-ingest-server"
        self.acceptThread = thread
        stateLock.unlock()
        thread.start()
    }

    public func stop() {
        stateLock.lock()
        running = false
        let fd = serverFD
        serverFD = -1
        acceptThread = nil
        stateLock.unlock()
        if fd >= 0 {
            close(fd)
        }
    }

    private func acceptLoop() {
        while isRunning {
            let fd = currentServerFD
            guard fd >= 0 else { break }

            var clientAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    accept(fd, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                if !isRunning { break }
                continue
            }
            handleClient(clientFD)
            close(clientFD)
        }
    }

    private func handleClient(_ clientFD: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65536)
        var rawData = Data()

        // Read HTTP headers + body up to 256 KB
        while rawData.count < 262_144 {
            let bytesRead = recv(clientFD, &buffer, buffer.count, 0)
            if bytesRead <= 0 { break }
            rawData.append(contentsOf: buffer[0..<bytesRead])
            if let parsed = parseHTTPRequest(from: rawData) {
                let response = handler.handle(parsed)
                writeHTTPResponse(response, to: clientFD)
                return
            }
        }
    }

    private func parseHTTPRequest(from data: Data) -> IngestHTTPRequest? {
        guard let separatorRange = data.range(of: Data("\r\n\r\n".utf8)) else {
            return nil
        }
        let headerData = data[..<separatorRange.lowerBound]
        guard let headerString = String(data: headerData, encoding: .utf8) else {
            return nil
        }
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0])
        let path = String(parts[1])

        var contentLength = 0
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if key == "content-length", let len = Int(value) {
                    contentLength = len
                }
            }
        }

        let bodyStart = separatorRange.upperBound
        let availableBody = data.count - bodyStart
        guard availableBody >= contentLength else {
            return nil
        }
        let body = Data(data[bodyStart..<(bodyStart + contentLength)])
        return IngestHTTPRequest(method: method, path: path, body: body)
    }

    private func writeHTTPResponse(_ response: IngestHTTPResponse, to clientFD: Int32) {
        let header = [
            "HTTP/1.1 \(response.statusCode) \(response.statusText)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(response.body.count)",
            "Access-Control-Allow-Origin: *",
            "Access-Control-Allow-Methods: GET, POST, OPTIONS",
            "Access-Control-Allow-Headers: Content-Type",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")

        var payload = Data(header.utf8)
        payload.append(response.body)

        payload.withUnsafeBytes { rawPtr in
            guard let base = rawPtr.baseAddress else { return }
            var sent = 0
            while sent < payload.count {
                let n = send(clientFD, base.advanced(by: sent), payload.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return running
    }

    private var currentServerFD: Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return serverFD
    }
}
