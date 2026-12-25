import Darwin
import Foundation
import HuantaiCore

/// Short-lived CLI client for the already-authorized Antigravity CLI (`agy`).
/// It runs only `agy --print /usage --output-format json`, discards stderr, never reads
/// credential files, never starts login, and never persists raw service descriptions.
public struct AgyQuotaClient: Sendable {
    private let environment: [String: String]

    public init() {
        environment = ProcessInfo.processInfo.environment
    }

    init(environment: [String: String]) {
        self.environment = environment
    }

    public func fetch(executable: URL? = nil, timeout: TimeInterval = 20) throws -> QuotaProviderSnapshot {
        guard timeout.isFinite, timeout > 0 else { throw AgyQuotaError.invalidTimeout }
        let executable = try executable ?? Self.findExecutable(environment: environment)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw AgyQuotaError.executableUnavailable
        }
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.environment = CLIEnvironment.forExecutable(executable, inheriting: environment)
        process.arguments = ["--print", "/usage", "--output-format", "json"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        // Deliberately discard stderr instead of collecting or persisting diagnostic/identity data.
        process.standardError = FileHandle.nullDevice
        defer {
            if process.isRunning {
                process.terminate()
                let shutdownDeadline = ProcessInfo.processInfo.systemUptime + 0.2
                while process.isRunning, ProcessInfo.processInfo.systemUptime < shutdownDeadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) }
            }
            try? output.fileHandleForReading.close()
        }
        do { try process.run() } catch {
            throw AgyQuotaError.launchFailed(code: (error as NSError).code)
        }
        let data = try readAll(
            descriptor: output.fileHandleForReading.fileDescriptor,
            deadline: ProcessInfo.processInfo.systemUptime + timeout,
            process: process)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AgyQuotaError.processExited(code: process.terminationStatus)
        }
        return try Self.decode(data, observedAt: Date())
    }

    public static func decode(_ data: Data, observedAt: Date = Date()) throws -> QuotaProviderSnapshot {
        guard !data.isEmpty, data.count <= 2 * 1024 * 1024 else {
            throw AgyQuotaError.invalidResponse
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw AgyQuotaError.invalidResponse
        }
        if let status = response.status?.uppercased(), status != "SUCCESS" {
            throw AgyQuotaError.commandFailed
        }
        guard let rawGroups = response.command?.data?.groups else {
            throw AgyQuotaError.invalidResponse
        }
        let tracks = rawGroups.compactMap { parseTrack($0) }
        guard !tracks.isEmpty else {
            throw AgyQuotaError.invalidResponse
        }
        return QuotaProviderSnapshot(
            pluginID: BuiltinPluginID.agyQuota,
            name: "AGY",
            tracks: tracks,
            observedAt: observedAt,
            status: "AGY CLI 实时读取",
            source: "agy-cli")
    }

    private static func findExecutable(environment: [String: String]) throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        if let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(fileURLWithPath: path)
        }
        for directory in CLIEnvironment.searchDirectories(in: environment) {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent("agy")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        throw AgyQuotaError.executableUnavailable
    }

    private func readAll(descriptor: Int32, deadline: TimeInterval, process: Process) throws -> Data {
        let originalFlags = fcntl(descriptor, F_GETFL)
        guard originalFlags >= 0, fcntl(descriptor, F_SETFL, originalFlags | O_NONBLOCK) == 0 else {
            throw AgyQuotaError.transportFailed
        }
        var buffer = Data()
        while ProcessInfo.processInfo.systemUptime < deadline {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { break }
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let ready = Darwin.poll(&pollDescriptor, 1, Int32(max(1, min(250, remaining * 1000))))
            if ready < 0 {
                if errno == EINTR { continue }
                throw AgyQuotaError.transportFailed
            }
            if ready == 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk.prefix(count))
                guard buffer.count <= 2 * 1024 * 1024 else { throw AgyQuotaError.responseTooLarge }
            } else if count == 0 {
                return buffer
            } else if errno != EAGAIN && errno != EINTR {
                throw AgyQuotaError.transportFailed
            }
        }
        throw AgyQuotaError.timeout
    }

    private static func parseTrack(_ raw: RawGroup) -> QuotaTrack? {
        let trimmedName = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        var weekly: QuotaWindow?
        var fiveHour: QuotaWindow?
        for bucket in raw.buckets {
            guard let window = parseWindow(bucket) else { continue }
            if bucket.window == "weekly", weekly == nil {
                weekly = window
            } else if bucket.window == "5h", fiveHour == nil {
                fiveHour = window
            }
        }
        let windows = [weekly, fiveHour].compactMap { $0 }
        guard !windows.isEmpty else { return nil }
        let id = canonicalGroupID(name: trimmedName, buckets: raw.buckets)
        let displayName: String
        switch id {
        case "gemini": displayName = "Gemini"
        case "claude-gpt": displayName = "Claude & GPT"
        default: displayName = trimmedName
        }
        return QuotaTrack(id: id, name: displayName, windows: windows)
    }

    private static func canonicalGroupID(name: String, buckets: [RawBucket]) -> String {
        let lowerName = name.lowercased()
        let bucketIDs = buckets.compactMap { $0.id?.lowercased() }
        if bucketIDs.contains(where: { $0.hasPrefix("gemini-") }) || lowerName.contains("gemini") {
            return "gemini"
        }
        if bucketIDs.contains(where: { $0.hasPrefix("3p-") })
            || lowerName.contains("claude") || lowerName.contains("gpt")
        {
            return "claude-gpt"
        }
        let slug = lowerName.map { ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let collapsed = String(slug).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? "agy-group" : collapsed
    }

    private static func parseWindow(_ bucket: RawBucket) -> QuotaWindow? {
        let durationMins: Int
        let id: String
        let label: String
        let isPrimary: Bool
        switch bucket.window {
        case "weekly":
            durationMins = 10080
            id = "weekly"
            label = "周额度"
            isPrimary = true
        case "5h":
            durationMins = 300
            id = "5h"
            label = "5h"
            isPrimary = false
        default: return nil
        }
        guard let remaining = bucket.remainingFraction,
            remaining.isFinite, remaining >= 0, remaining <= 1,
            let resetString = bucket.resetTime,
            let resetDate = parseISO8601(resetString),
            resetDate.timeIntervalSince1970.isFinite,
            resetDate.timeIntervalSince1970 > 0,
            resetDate.timeIntervalSince1970 <= Date.distantFuture.timeIntervalSince1970
        else { return nil }
        let usedPercent = min(100, max(0, (1.0 - remaining) * 100.0))
        return QuotaWindow(
            id: id, label: label, usedPercent: usedPercent,
            windowDurationMins: durationMins, resetsAt: resetDate, isPrimary: isPrimary)
    }

    private static func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    private struct Response: Decodable {
        var status: String?
        var command: CommandPayload?
    }

    private struct CommandPayload: Decodable {
        var name: String?
        var data: UsageData?
    }

    private struct UsageData: Decodable {
        var groups: [RawGroup]?
    }

    private struct RawGroup: Decodable {
        var name: String
        var buckets: [RawBucket]
    }

    private struct RawBucket: Decodable {
        var id: String?
        var window: String?
        var remainingFraction: Double?
        var resetTime: String?

        enum CodingKeys: String, CodingKey {
            case id, window
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }
}

/// Error descriptions contain only fixed categories and numeric codes, never raw service data.
public enum AgyQuotaError: LocalizedError, Equatable {
    case executableUnavailable
    case invalidTimeout
    case launchFailed(code: Int)
    case transportFailed
    case timeout
    case responseTooLarge
    case processExited(code: Int32)
    case commandFailed
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .executableUnavailable: return "未找到可执行的 AGY CLI。"
        case .invalidTimeout: return "AGY 用量读取超时需为有效正数。"
        case .launchFailed(let code): return "AGY CLI 启动失败（系统码 \(code)）。"
        case .transportFailed: return "AGY 用量读取的本地输出通道失败。"
        case .timeout: return "AGY 用量读取超时。"
        case .responseTooLarge: return "AGY 用量响应超出安全大小。"
        case .processExited(let code): return "AGY CLI 提前退出（状态 \(code)）。"
        case .commandFailed: return "AGY CLI 未能返回成功状态。"
        case .invalidResponse: return "AGY CLI 未返回有效用量响应。"
        }
    }
}
