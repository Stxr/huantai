import CoreFoundation
import Foundation
import HuantaiCore

/// Bounded reverse scanner for Codex JSONL `token_count` / `compacted` events.
public final class SessionTokenUsageScanner: @unchecked Sendable {
    public init() {}

    private struct Entry {
        var size: UInt64
        var modified: Date?
        var inode: UInt64?
        var usage: SessionTokenUsage?
    }

    private var cache: [String: Entry] = [:]

    public func scan(_ url: URL) -> SessionTokenUsage? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            let modified = attributes[.modificationDate] as? Date
            let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
            if let old = cache[url.path], old.size == size, old.modified == modified, old.inode == inode {
                return old.usage
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let start = size > 8 * 1024 * 1024 ? size - 8 * 1024 * 1024 : 0
            try file.seek(toOffset: start)
            let data = try file.read(upToCount: Int(size - start)) ?? Data()
            let usage = Self.decodeTail(data, startsMidFile: start > 0)
            if cache.count >= 2048 { cache.removeAll(keepingCapacity: true) }
            cache[url.path] = Entry(size: size, modified: modified, inode: inode, usage: usage)
            return usage
        } catch { return nil }
    }

    public static func decodeTail(_ data: Data, startsMidFile: Bool = false) -> SessionTokenUsage? {
        let lines = data.split(separator: 10, omittingEmptySubsequences: false)
        var compacted = false
        for line in (startsMidFile ? Array(lines.dropFirst()) : lines).reversed() {
            guard let event = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else {
                continue
            }
            let payload = event["payload"] as? [String: Any] ?? [:]
            if event["type"] as? String == "compacted"
                || (event["type"] as? String == "event_msg"
                    && payload["type"] as? String == "context_compacted")
            {
                compacted = true
            }
            if event["type"] as? String == "event_msg", payload["type"] as? String == "token_count",
                let info = payload["info"] as? [String: Any],
                let usage = normalize(
                    info: info, measuredAt: event["timestamp"] as? String, compacted: compacted)
            {
                return usage
            }
        }
        return nil
    }

    static func normalize(info: [String: Any], measuredAt: String?, compacted: Bool) -> SessionTokenUsage? {
        let total = number((info["total_token_usage"] as? [String: Any])?["total_tokens"])
        let context = compacted ? nil : number((info["last_token_usage"] as? [String: Any])?["input_tokens"])
        guard total != nil || context != nil else { return nil }
        let window = number(info["model_context_window"])
        return SessionTokenUsage(
            totalTokens: total,
            contextTokens: context,
            contextWindow: window == 0 ? nil : window,
            measuredAt: measuredAt,
            compacted: compacted)
    }

    private static func number(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber,
            CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue >= 0,
            value.doubleValue <= 9_007_199_254_740_991,
            value.doubleValue.rounded(.towardZero) == value.doubleValue
        else { return nil }
        return value.intValue
    }
}
