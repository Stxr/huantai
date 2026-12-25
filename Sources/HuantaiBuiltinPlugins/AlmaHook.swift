import Darwin
import Foundation
import HuantaiCore

extension SessionStore {
    public var almaBridgeDirectory: URL {
        AlmaSessionPlugin.bridgeDirectory(in: dataDirectory)
    }

    public func receiveAlmaHook(_ data: Data) throws {
        guard let event = try? JSONDecoder().decode(AlmaHook.self, from: data),
            let id = event.input.threadId ?? event.input.context?.threadId,
            SourceOpening.almaURL(sessionID: id) != nil
        else { return }
        try FileManager.default.createDirectory(
            at: almaBridgeDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let directory = try AlmaBridge.openDirectory(almaBridgeDirectory)
        defer { close(directory) }
        // Lock a stable inode across replacement of sessions.json.
        guard flock(directory, LOCK_EX) == 0 else { throw POSIXError(.EIO) }
        defer { flock(directory, LOCK_UN) }
        let now = Date().timeIntervalSince1970
        var snapshot: AlmaBridge
        do {
            snapshot = try AlmaBridge.load(directory, now: now)
        } catch POSIXError.ENOENT {
            snapshot = AlmaBridge(version: 1, sessions: [])
        }
        guard snapshot.apply(event, id: id, now: now) else { return }
        try snapshot.save(directory)
    }
}

private struct AlmaHook: Decodable {
    enum Name: String, Decodable {
        case created = "thread.created"
        case activated = "thread.activated"
        case deleted = "thread.deleted"
        case sending = "chat.message.willSend"
        case received = "chat.message.didReceive"
        case start = "tool.willExecute"
        case finish = "tool.didExecute"
        case error = "tool.onError"
    }

    let hook: Name
    let input: Input

    struct Input: Decodable {
        struct Context: Decodable { let threadId: String? }
        let threadId, title, model, tool: String?
        let context: Context?
        let response: Response?
    }

    struct Response: Decodable {
        struct Usage: Decodable {
            let promptTokens, completionTokens: Int?

            private enum Keys: CodingKey { case promptTokens, completionTokens }

            init(from decoder: Decoder) throws {
                let values = try? decoder.container(keyedBy: Keys.self)
                func count(_ key: Keys) -> Int? {
                    guard let n = try? values?.decode(Int.self, forKey: key),
                        (0...9_007_199_254_740_991).contains(n)
                    else { return nil }
                    return n
                }
                promptTokens = count(.promptTokens)
                completionTokens = count(.completionTokens)
            }
        }
        let finishReasonNormalized, finishReason: String?
        let usage: Usage?

        var state: AlmaState {
            switch finishReasonNormalized?.isEmpty == false ? finishReasonNormalized : finishReason {
            case "tool-calls", "tool_calls", "tool_use": return .running
            case "stop", "end_turn", "completed": return .completed
            default: return .unknown
            }
        }
    }
}

extension AlmaBridge {
    fileprivate mutating func apply(_ event: AlmaHook, id: String, now: Double) -> Bool {
        func text(_ value: String?, _ limit: Int) -> String? {
            guard let value else { return nil }
            let clean = String(value.unicodeScalars.prefix(limit * 4)).split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            return clean.isEmpty ? nil : String(clean.unicodeScalars.prefix(limit))
        }

        let index = sessions.firstIndex { $0.id == id }
        let input = event.input
        if deleted?.contains(id) == true { return false }
        var row =
            index.map { sessions[$0] }
            ?? Entry(
                id: id, title: "Alma · " + id.prefix(10),
                updatedAt: now, state: .idle)
        switch event.hook {
        case .deleted:
            if let index { sessions.remove(at: index) }
            // A late reply in another process must not recreate a deleted thread.
            deleted = Array(((deleted ?? []) + [id]).suffix(500))
            return true
        case .created, .activated:
            row.title = text(input.title, 160) ?? row.title
            row.model = text(input.model, 100) ?? row.model
        case .sending, .received:
            row.model = text(input.model, 100) ?? row.model
            row.updatedAt = now
            row.tool = nil
            row.state = .running
            if event.hook == .received {
                row.state = input.response?.state ?? .unknown
                row.inputTokens = input.response?.usage?.promptTokens
                row.outputTokens = input.response?.usage?.completionTokens
            }
        case .start, .finish, .error:
            guard index != nil else { return false }
            let tool = text(input.tool, 80)
            if event.hook == .start {
                row.state = .running
                row.tool = tool
            } else {
                guard row.state == .running else { return false }
                if tool == row.tool { row.tool = nil }
            }
            row.updatedAt = now
        }
        if let index { sessions[index] = row } else { sessions.append(row) }
        return true
    }

    fileprivate mutating func save(_ directory: Int32) throws {
        sessions.sort { $0.updatedAt > $1.updatedAt }
        sessions = Array(sessions.prefix(500))
        for i in sessions.indices { sessions[i].preview = nil }
        let data = try JSONEncoder().encode(self)
        guard data.count <= 4 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        let temp = "." + UUID().uuidString
        let fd = openat(directory, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlinkat(directory, temp, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
        guard renameat(directory, temp, directory, "sessions.json") == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
