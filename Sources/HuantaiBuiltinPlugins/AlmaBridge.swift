import Darwin
import Foundation
import HuantaiCore

struct AlmaBridge: Codable {
    let version: Int
    var sessions: [Entry]
    var deleted: [String]?

    struct Entry: Codable {
        let id: String
        var title: String
        var updatedAt: Double
        var state: AlmaState
        var preview: String?
        var model: String?
        var tool: String?
        var inputTokens: Int?
        var outputTokens: Int?

        var usage: SessionTokenUsage? {
            guard let inputTokens, let outputTokens, inputTokens >= 0, outputTokens >= 0,
                inputTokens <= Int.max - outputTokens
            else { return nil }
            return SessionTokenUsage(totalTokens: inputTokens + outputTokens, compacted: false)
        }
    }

    static func read(from directory: URL) throws -> [Entry] {
        let fd = try openDirectory(directory)
        defer { close(fd) }
        return try load(fd, now: Date().timeIntervalSince1970).sessions
    }

    static func openDirectory(_ directory: URL) throws -> Int32 {
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return fd
    }

    static func load(_ directory: Int32, now: Double) throws -> Self {
        let fd = openat(directory, "sessions.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 4 * 1024 * 1024,
            let data = try file.readToEnd()
        else { throw CocoaError(.fileReadCorruptFile) }
        var snapshot = try JSONDecoder().decode(Self.self, from: data)
        var ids = Set<String>()
        guard snapshot.version == 1,
            snapshot.sessions.allSatisfy({
                SourceOpening.almaURL(sessionID: $0.id) != nil && ids.insert($0.id).inserted
                    && (Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970)
                        .contains($0.updatedAt)
            })
        else { throw CocoaError(.fileReadCorruptFile) }
        for i in snapshot.sessions.indices
        where snapshot.sessions[i].state == .running
            && now - snapshot.sessions[i].updatedAt >= 1800
        {
            snapshot.sessions[i].state = .unknown
            snapshot.sessions[i].tool = nil
        }
        return snapshot
    }
}
