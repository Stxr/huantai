import Foundation
import Network
import XCTest

@testable import HuantaiBuiltinPlugins
@testable import HuantaiCore

final class OrcaBridgeTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        BuiltinPlugins.installAsDefault()
    }
    func testOrcaOpenTargetValidatesAndNormalizesURLs() throws {
        let dataDir = URL(fileURLWithPath: "/tmp/orca-data", isDirectory: true)
        let canonical = dataDir.resolvingSymlinksInPath().standardizedFileURL.path
        let urlString = try XCTUnwrap(
            SourceOpening.orcaURL(
                workspaceID: "folder:abc-123", dataDirectory: dataDir, sessionID: "sess-1",
                terminalID: "term_2"))
        XCTAssertEqual(SessionStore.validatedOpenURL(urlString), urlString)
        XCTAssertEqual(SessionStore.validatedOpenURL("orca://open"), "orca://open")
        XCTAssertEqual(SessionStore.validatedOpenURL("orca://open/"), "orca://open")

        let parsed = try XCTUnwrap(OrcaOpenTarget(url: try XCTUnwrap(URL(string: urlString))))
        XCTAssertEqual(parsed.workspaceID, "folder:abc-123")
        XCTAssertEqual(parsed.dataDir, canonical)
        XCTAssertEqual(parsed.sessionID, "sess-1")
        XCTAssertEqual(parsed.terminalID, "term_2")
        XCTAssertTrue(parsed.isFolderWorkspace)

        for invalid in [
            "orca://pair?code=abc",
            "orca://open?workspace=folder:1",
            "orca://open?workspace=folder:1&dataDir=relative/path",
            "orca://open?workspace=folder:1&dataDir=/tmp&extra=1",
            "orca://open?workspace=folder:1&dataDir=/tmp&session=bad/id",
            "orca://open?workspace=folder:1&dataDir=/tmp#frag",
            "orca://user@open?workspace=folder:1&dataDir=/tmp",
        ] {
            XCTAssertNil(SessionStore.validatedOpenURL(invalid), "Expected invalid: \(invalid)")
        }
    }

    func testDiscoveryRejectsInsecurePermissionsAndMismatchedDataDir() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "huantai-orca-disc-" + UUID().uuidString, isDirectory: true)
        let bridgeDir = root.appendingPathComponent("huantai-bridge", isDirectory: true)
        try FileManager.default.createDirectory(
            at: bridgeDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: root) }

        let canonical = root.resolvingSymlinksInPath().standardizedFileURL.path
        let discoveryURL = bridgeDir.appendingPathComponent("desktop.json")
        let token = String(repeating: "a", count: 64)
        let payload: [String: Any] = [
            "protocolVersion": 1,
            "instanceId": "inst-1",
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "dataDir": canonical,
            "endpoint": "http://127.0.0.1:42424/huantai/orca-bridge/v1/open",
            "token": token,
            "startedAt": Date().timeIntervalSince1970 * 1000,
        ]
        try JSONSerialization.data(withJSONObject: payload).write(to: discoveryURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: discoveryURL.path)

        // 0755 directory is rejected.
        XCTAssertThrowsError(try OrcaBridgeDiscovery.read(in: canonical))

        // Tighten directory to 0700 -> accepted.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bridgeDir.path)
        let valid = try OrcaBridgeDiscovery.read(in: canonical)
        XCTAssertEqual(valid.instanceId, "inst-1")

        // World-readable discovery file is rejected.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: discoveryURL.path)
        XCTAssertThrowsError(try OrcaBridgeDiscovery.read(in: canonical))
    }

    func testBridgeClientSendsAuthenticatedRequestAndHandlesFallback() async throws {
        let token = String(repeating: "b", count: 64)
        let dataDir = FileManager.default.temporaryDirectory.appendingPathComponent(
            "huantai-orca-http-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }
        let canonical = dataDir.resolvingSymlinksInPath().standardizedFileURL.path

        let target = try XCTUnwrap(
            OrcaOpenTarget(
                workspaceID: "folder:notes-1", dataDir: canonical, sessionID: "sess-99"))

        // Real loopback HTTP server responding with `opened`.
        let server = try LoopbackMockServer(expectedToken: token, responseStatus: "opened")
        defer { server.stop() }
        let discovery = OrcaBridgeDiscovery(
            protocolVersion: 1, instanceId: "inst-live", pid: Int(getpid()), dataDir: canonical,
            endpoint: "http://127.0.0.1:\(server.port)/huantai/orca-bridge/v1/open",
            token: token, startedAt: Date().timeIntervalSince1970 * 1000)

        let client = OrcaBridgeClient(
            readDiscovery: { _ in discovery },
            cliFallback: { _, _ in XCTFail("Fallback should not run when bridge succeeds") })
        try await client.open(target, deadline: ProcessInfo.processInfo.systemUptime + 5)

        // When discovery is missing for a git worktree, CLI fallback runs.
        let worktreeTarget = try XCTUnwrap(
            OrcaOpenTarget(workspaceID: "repo1::/tmp/demo", dataDir: canonical, sessionID: "sess-wt"))
        var fallbackWorkspace: String?
        let fallbackClient = OrcaBridgeClient(
            readDiscovery: { _ in throw OrcaBridgeError.missingDiscovery(isFolder: false) },
            cliFallback: { target, _ in fallbackWorkspace = target.workspaceID },
            retryDelay: 10_000_000,
            fallbackAfterMissingSeconds: 0)
        try await fallbackClient.open(worktreeTarget, deadline: ProcessInfo.processInfo.systemUptime + 2)
        XCTAssertEqual(fallbackWorkspace, "repo1::/tmp/demo")

        // When discovery is missing for a folder workspace, fails clearly without invoking CLI.
        let folderFallbackClient = OrcaBridgeClient(
            readDiscovery: { _ in throw OrcaBridgeError.missingDiscovery(isFolder: false) },
            cliFallback: { _, _ in XCTFail("CLI cannot activate folder workspaces") },
            retryDelay: 10_000_000,
            fallbackAfterMissingSeconds: 0)
        do {
            try await folderFallbackClient.open(target, deadline: ProcessInfo.processInfo.systemUptime + 2)
            XCTFail("Expected missingDiscovery error for folder workspace")
        } catch let error as OrcaBridgeError {
            guard case .missingDiscovery(let isFolder) = error, isFolder else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }
}

private final class LoopbackMockServer: @unchecked Sendable {
    let port: UInt16
    private let listener: NWListener
    private let queue = DispatchQueue(label: "huantai.orca-bridge-test-server")

    init(expectedToken: String, responseStatus: String) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        let queue = self.queue
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.readHTTPRequest(on: connection, accumulated: Data()) { headers, body in
                let authorized = headers.contains("Authorization: Bearer \(expectedToken)")
                let json = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
                let responseBody: Data
                let statusLine: String
                if authorized {
                    let reply: [String: Any] = [
                        "protocolVersion": 1,
                        "requestId": json["requestId"] as? String ?? "",
                        "workspaceId": json["workspaceId"] as? String ?? "",
                        "status": responseStatus,
                    ]
                    responseBody = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
                    statusLine = "HTTP/1.1 200 OK"
                } else {
                    responseBody = Data("{\"error\":\"unauthorized\"}".utf8)
                    statusLine = "HTTP/1.1 401 Unauthorized"
                }
                var raw = Data(
                    "\(statusLine)\r\nContent-Type: application/json\r\nContent-Length: \(responseBody.count)\r\nConnection: close\r\n\r\n"
                        .utf8)
                raw.append(responseBody)
                connection.send(content: raw, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        XCTAssertEqual(ready.wait(timeout: .now() + 3), .success)
        self.port = listener.port?.rawValue ?? 0
        XCTAssertNotEqual(self.port, 0)
    }

    func stop() {
        listener.cancel()
    }

    private static func readHTTPRequest(
        on connection: NWConnection, accumulated: Data, completion: @escaping (String, Data) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            var buffer = accumulated
            if let data { buffer.append(data) }
            let delimiter = Data("\r\n\r\n".utf8)
            if let range = buffer.range(of: delimiter) {
                let headerData = buffer[..<range.lowerBound]
                let headers = String(decoding: headerData, as: UTF8.self)
                let body = Data(buffer[range.upperBound...])
                let contentLength =
                    headers.split(separator: "\r\n").compactMap { line -> Int? in
                        let lower = line.lowercased()
                        guard lower.hasPrefix("content-length:") else { return nil }
                        let trimmed = line.dropFirst("content-length:".count)
                            .trimmingCharacters(in: .whitespaces)
                        return Int(trimmed)
                    }.first ?? 0
                if body.count >= contentLength || isComplete {
                    completion(headers, Data(body.prefix(contentLength)))
                    return
                }
            }
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            Self.readHTTPRequest(on: connection, accumulated: buffer, completion: completion)
        }
    }
}
