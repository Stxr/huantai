import Darwin
import Foundation
import HuantaiCore

/// The target travels only inside Huantai; Orca is activated separately before bridge/CLI navigation.
struct OrcaOpenTarget: Equatable {
    let workspaceID: String
    let dataDir: String
    let sessionID: String?
    let terminalID: String?

    init?(workspaceID: String, dataDir: String, sessionID: String? = nil, terminalID: String? = nil) {
        guard Self.validWorkspaceID(workspaceID),
            let canonical = Self.canonicalDirectory(dataDir)
        else { return nil }
        if let sessionID, !Self.validIdentifier(sessionID) { return nil }
        if let terminalID, !Self.validIdentifier(terminalID) { return nil }
        self.workspaceID = workspaceID
        self.dataDir = canonical
        self.sessionID = sessionID
        self.terminalID = terminalID
    }

    init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == "orca", components.host?.lowercased() == "open",
            ["", "/"].contains(components.path), components.user == nil,
            components.password == nil, components.port == nil, components.fragment == nil,
            let items = components.queryItems, !items.isEmpty
        else { return nil }
        let names = items.map(\.name)
        let allowed: Set<String> = ["workspace", "dataDir", "session", "terminal"]
        guard Set(names).count == names.count, names.allSatisfy({ allowed.contains($0) }),
            let workspace = items.first(where: { $0.name == "workspace" })?.value,
            let directory = items.first(where: { $0.name == "dataDir" })?.value
        else { return nil }
        let session = items.first(where: { $0.name == "session" })?.value
        let terminal = items.first(where: { $0.name == "terminal" })?.value
        if items.contains(where: { $0.name == "session" }) && session == nil { return nil }
        if items.contains(where: { $0.name == "terminal" }) && terminal == nil { return nil }
        self.init(workspaceID: workspace, dataDir: directory, sessionID: session, terminalID: terminal)
    }

    static func validWorkspaceID(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 1024,
            value.trimmingCharacters(in: .whitespacesAndNewlines) == value,
            !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return false }
        return true
    }

    static func validIdentifier(_ value: String) -> Bool {
        !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && value.range(of: "^[A-Za-z0-9_:-]{1,128}$", options: .regularExpression) != nil
    }

    static func canonicalDirectory(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.utf8.count <= 3072,
            !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL.path
    }

    var isFolderWorkspace: Bool {
        workspaceID.hasPrefix("folder:")
    }

    var urlString: String {
        var components = URLComponents(string: SourceOpening.orcaURL)!
        var items = [
            URLQueryItem(name: "workspace", value: workspaceID),
            URLQueryItem(name: "dataDir", value: dataDir),
        ]
        if let sessionID { items.append(URLQueryItem(name: "session", value: sessionID)) }
        if let terminalID { items.append(URLQueryItem(name: "terminal", value: terminalID)) }
        components.queryItems = items
        return components.url!.absoluteString
    }
}

enum OrcaBridgeError: LocalizedError {
    case missingDiscovery(isFolder: Bool)
    case invalidDiscovery
    case invalidResponse
    case responseTooLarge
    case deadline
    case result(String)
    case cliFallbackFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingDiscovery(let isFolder):
            return isFolder
                ? "Orca 文件夹工作区跳转需要安装并启用换台 Orca 桥接插件（huantai-session-bridge）。"
                : "Orca 桥接插件未就绪，且无法通过 Orca CLI 切换目标工作区；请确认 Orca 窗口与插件已启用。"
        case .invalidDiscovery:
            return "Orca 桥接发现文件无效、权限不安全或与来源数据目录不匹配。"
        case .invalidResponse:
            return "Orca 桥接返回了无效或不匹配的确认。"
        case .responseTooLarge:
            return "Orca 桥接响应过大。"
        case .deadline:
            return "Orca 桥接未在期限内确认工作区已打开；请确认 Orca 窗口与桥接插件已就绪。"
        case .result(let status):
            switch status {
            case "not-found": return "Orca 未找到目标工作区或终端。"
            case "unsupported-target": return "Orca 暂不支持打开此目标。"
            case "action-failed": return "Orca 切换到目标工作区失败。"
            case "unavailable": return "Orca 桌面窗口当前不可用。"
            case "instance-mismatch": return "Orca 实例已变化，请重试。"
            case "invalid-request": return "Orca 桥接拒绝了切换请求。"
            default: return "Orca 桥接未确认切换成功。"
            }
        case .cliFallbackFailed(let detail):
            return detail.isEmpty ? "通过 Orca CLI 切换工作区失败。" : "通过 Orca CLI 切换工作区失败：\(detail)"
        }
    }
}

struct OrcaBridgeDiscovery: Decodable {
    let protocolVersion: Int
    let instanceId: String
    let pid: Int
    let dataDir: String
    let endpoint: String
    let token: String
    let startedAt: Double

    func validated(for dataDir: String) throws -> URL {
        guard protocolVersion == 1, pid > 0,
            !instanceId.isEmpty, instanceId.utf8.count <= 512,
            !instanceId.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            self.dataDir == dataDir,
            OrcaOpenTarget.canonicalDirectory(self.dataDir) == self.dataDir,
            token.utf8.count == 64,
            token.range(of: "^[A-Fa-f0-9]{64}$", options: .regularExpression) != nil,
            startedAt.isFinite, startedAt > 0,
            let components = URLComponents(string: endpoint), let port = components.port,
            (1...65535).contains(port),
            endpoint == "http://127.0.0.1:\(port)/huantai/orca-bridge/v1/open",
            let url = components.url
        else { throw OrcaBridgeError.invalidDiscovery }
        return url
    }

    static func read(in dataDir: String) throws -> Self {
        let directory = URL(fileURLWithPath: dataDir)
            .appendingPathComponent("huantai-bridge", isDirectory: true)
        let directoryFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else {
            throw errno == ENOENT
                ? OrcaBridgeError.missingDiscovery(isFolder: false) : .invalidDiscovery
        }
        defer { Darwin.close(directoryFD) }
        var directoryInfo = stat()
        guard fstat(directoryFD, &directoryInfo) == 0,
            directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o7777 == 0o700
        else { throw OrcaBridgeError.invalidDiscovery }
        let descriptor = openat(directoryFD, "desktop.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw errno == ENOENT
                ? OrcaBridgeError.missingDiscovery(isFolder: false) : .invalidDiscovery
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == getuid(), info.st_mode & 0o7777 == 0o600,
            info.st_size > 0, info.st_size <= 16 * 1024
        else { throw OrcaBridgeError.invalidDiscovery }
        do {
            let data = try handle.read(upToCount: 16 * 1024 + 1) ?? Data()
            guard data.count <= 16 * 1024 else { throw OrcaBridgeError.invalidDiscovery }
            let discovery = try JSONDecoder().decode(Self.self, from: data)
            _ = try discovery.validated(for: dataDir)
            return discovery
        } catch {
            throw OrcaBridgeError.invalidDiscovery
        }
    }

    static func isReady(in dataDir: String) -> Bool {
        guard let discovery = try? read(in: dataDir) else { return false }
        return kill(pid_t(discovery.pid), 0) == 0 || errno == EPERM
    }
}

protocol OrcaBridgeTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// One bounded, ephemeral connection. Refuse redirects before credentials could leave loopback.
struct OrcaBridgeHTTPTransport: OrcaBridgeTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let transfer = OrcaBridgeTransfer()
        return try await transfer.send(request)
    }
}

private final class OrcaBridgeTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let limit = 64 * 1024
    private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    private var session: URLSession?
    private var response: HTTPURLResponse?
    private var data = Data()
    private var failure: Error?

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = [:]
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = request.timeoutInterval
            configuration.timeoutIntervalForResource = request.timeoutInterval
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session
            session.dataTask(with: request).resume()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        failure = OrcaBridgeError.invalidResponse
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let response = response as? HTTPURLResponse,
            response.expectedContentLength <= Int64(Self.limit),
            response.mimeType?.lowercased() == "application/json"
        else {
            failure =
                response.expectedContentLength > Int64(Self.limit)
                ? OrcaBridgeError.responseTooLarge : .invalidResponse
            completionHandler(.cancel)
            return
        }
        self.response = response
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard self.data.count + data.count <= Self.limit else {
            failure = OrcaBridgeError.responseTooLarge
            dataTask.cancel()
            return
        }
        self.data.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer {
            continuation = nil
            session.finishTasksAndInvalidate()
            self.session = nil
        }
        if let error = failure ?? error {
            continuation?.resume(throwing: error)
        } else if let response {
            continuation?.resume(returning: (data, response))
        } else {
            continuation?.resume(throwing: OrcaBridgeError.invalidResponse)
        }
    }
}

struct OrcaBridgeClient {
    var transport: any OrcaBridgeTransport = OrcaBridgeHTTPTransport()
    var readDiscovery: (String) throws -> OrcaBridgeDiscovery = OrcaBridgeDiscovery.read
    var cliFallback: ((OrcaOpenTarget, TimeInterval) throws -> Void)? = OrcaBridgeClient.defaultCLIFallback
    var retryDelay: UInt64 = 150_000_000
    var fallbackAfterMissingSeconds: TimeInterval = 1.2

    private struct Payload: Encodable {
        let protocolVersion = 1
        let instanceId: String
        let requestId: String
        let workspaceId: String
        let dataDir: String
        let sessionId: String?
        let terminalId: String?
        let expiresAt: Int64
    }

    private struct Result: Decodable {
        let protocolVersion: Int
        let requestId: String
        let workspaceId: String
        let status: String
    }

    func open(_ target: OrcaOpenTarget, deadline: TimeInterval) async throws {
        let started = ProcessInfo.processInfo.systemUptime
        let requestID = UUID().uuidString
        let remaining = min(15, deadline - started)
        guard remaining > 0 else { throw OrcaBridgeError.deadline }
        let expiresAt = Int64((Date().timeIntervalSince1970 + remaining) * 1000)
        var sawMissingDiscovery = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            do {
                let discovery = try readDiscovery(target.dataDir)
                let endpoint = try discovery.validated(for: target.dataDir)
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("Bearer " + discovery.token, forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.timeoutInterval = max(0.001, deadline - ProcessInfo.processInfo.systemUptime)
                request.httpBody = try JSONEncoder().encode(
                    Payload(
                        instanceId: discovery.instanceId, requestId: requestID,
                        workspaceId: target.workspaceID, dataDir: target.dataDir,
                        sessionId: target.sessionID, terminalId: target.terminalID,
                        expiresAt: expiresAt))
                let (data, response) = try await transport.send(request)
                guard data.count <= 64 * 1024,
                    response.mimeType?.lowercased() == "application/json",
                    let result = try? JSONDecoder().decode(Result.self, from: data),
                    result.protocolVersion == 1, result.requestId == requestID,
                    result.workspaceId == target.workspaceID
                else { throw OrcaBridgeError.invalidResponse }
                let allowedHTTP: Set<Int>
                switch result.status {
                case "not-ready": allowedHTTP = [200, 503]
                case "invalid-request": allowedHTTP = [200, 400]
                case "instance-mismatch": allowedHTTP = [200, 409]
                case "opened", "accepted", "not-found", "unsupported-target",
                    "action-failed", "unavailable", "timeout":
                    allowedHTTP = [200]
                default: throw OrcaBridgeError.invalidResponse
                }
                guard allowedHTTP.contains(response.statusCode) else {
                    throw OrcaBridgeError.invalidResponse
                }
                if result.status == "opened" {
                    guard ProcessInfo.processInfo.systemUptime <= deadline else {
                        throw OrcaBridgeError.deadline
                    }
                    return
                }
                if !["not-ready", "accepted"].contains(result.status) {
                    throw OrcaBridgeError.result(result.status)
                }
            } catch let error as OrcaBridgeError {
                if case .missingDiscovery = error {
                    sawMissingDiscovery = true
                    if ProcessInfo.processInfo.systemUptime - started >= fallbackAfterMissingSeconds {
                        return try runFallbackIfAvailable(target: target, deadline: deadline)
                    }
                } else {
                    throw error
                }
            } catch {
                // Transient transport error (e.g. stale discovery file after worker restart).
                // If discovery belongs to a dead PID, allow CLI fallback after the short grace period.
                if ProcessInfo.processInfo.systemUptime - started >= fallbackAfterMissingSeconds,
                    !OrcaBridgeDiscovery.isReady(in: target.dataDir)
                {
                    return try runFallbackIfAvailable(target: target, deadline: deadline)
                }
            }
            let delay = min(
                Double(retryDelay), max(0, deadline - ProcessInfo.processInfo.systemUptime) * 1e9)
            if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay)) }
        }
        if sawMissingDiscovery {
            return try runFallbackIfAvailable(target: target, deadline: deadline)
        }
        throw OrcaBridgeError.deadline
    }

    private func runFallbackIfAvailable(target: OrcaOpenTarget, deadline: TimeInterval) throws {
        if target.terminalID == nil && target.isFolderWorkspace {
            throw OrcaBridgeError.missingDiscovery(isFolder: true)
        }
        guard let cliFallback else {
            throw OrcaBridgeError.missingDiscovery(isFolder: target.isFolderWorkspace)
        }
        try cliFallback(target, deadline)
    }

    static func defaultCLIFallback(target: OrcaOpenTarget, deadline: TimeInterval) throws {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0.2 else { throw OrcaBridgeError.deadline }
        guard let executable = orcaCLIExecutable() else {
            throw OrcaBridgeError.missingDiscovery(isFolder: target.isFolderWorkspace)
        }
        let arguments: [String]
        if let terminalID = target.terminalID {
            arguments = ["terminal", "switch", "--terminal", terminalID, "--json"]
        } else if !target.isFolderWorkspace {
            arguments = ["worktree", "activate", "--worktree", "id:" + target.workspaceID, "--json"]
        } else {
            throw OrcaBridgeError.missingDiscovery(isFolder: true)
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + min(remaining, 10), execute: timeout)
        defer {
            timeout.cancel()
            try? stdout.fileHandleForReading.close()
            try? stderr.fileHandleForReading.close()
        }
        let outData = (try? stdout.fileHandleForReading.read(upToCount: 64 * 1024)) ?? Data()
        let errData = (try? stderr.fileHandleForReading.read(upToCount: 16 * 1024)) ?? Data()
        process.waitUntilExit()
        if process.terminationStatus == 0 {
            if let envelope = try? JSONSerialization.jsonObject(with: outData) as? [String: Any],
                envelope["ok"] as? Bool == true
            {
                return
            }
            if outData.isEmpty { return }
        }
        let detail: String
        if let envelope = try? JSONSerialization.jsonObject(with: outData) as? [String: Any],
            let error = envelope["error"] as? [String: Any],
            let message = error["message"] as? String
        {
            detail = message
        } else {
            detail = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        throw OrcaBridgeError.cliFallbackFailed(String(detail.prefix(200)))
    }

    static func orcaCLIExecutable(
        candidates: [URL] = [
            URL(fileURLWithPath: "/Applications/Orca.app/Contents/Resources/bin/orca"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Applications/Orca.app/Contents/Resources/bin/orca"),
        ]
    ) -> URL? {
        let fm = FileManager.default
        if let app = SourceOpening.orcaApplication() {
            let bundled = app.appendingPathComponent("Contents/Resources/bin/orca")
            if fm.isExecutableFile(atPath: bundled.path) { return bundled }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }
}

/// Covers application activation and bridge/CLI confirmation with a single deadline and callback.
final class OrcaOpenOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var completion: ((Error?) -> Void)?
    private var timeout: DispatchWorkItem?
    private let deadline: TimeInterval
    private let client: OrcaBridgeClient

    init(
        client: OrcaBridgeClient = .init(), timeout: TimeInterval = 15,
        completion: @escaping (Error?) -> Void
    ) {
        self.client = client
        self.completion = completion
        self.deadline = ProcessInfo.processInfo.systemUptime + timeout
        let item = DispatchWorkItem { [self] in finish(OrcaBridgeError.deadline) }
        self.timeout = item
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: item)
    }

    func launched(error: Error?, target: OrcaOpenTarget?) {
        if let error {
            finish(error)
            return
        }
        guard let target else {
            finish(nil)
            return
        }
        Task {
            do {
                try await client.open(target, deadline: deadline)
                finish(nil)
            } catch { finish(error) }
        }
    }

    private func finish(_ error: Error?) {
        lock.lock()
        let callback = completion
        completion = nil
        timeout?.cancel()
        timeout = nil
        lock.unlock()
        if let callback { DispatchQueue.main.async { callback(error) } }
    }
}
