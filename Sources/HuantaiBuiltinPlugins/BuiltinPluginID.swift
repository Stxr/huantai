import CryptoKit
import Foundation
import HuantaiCore

/// Well-known IDs for the default built-in plugins.
public enum BuiltinPluginID {
    public static let codex = "codex"
    public static let codexRemote = "codex-remote"
    public static let botmux = "botmux"
    public static let deepSeekHarness = "deepseek-harness"
    public static let orca = "orca"
    public static let alma = "alma"
    public static let codexQuota = "codex-quota"
    public static let agyQuota = "agy-quota"
    public static let localWeb = "local-web"
    public static let feishuBot = "feishu-bot"
    public static let taskHooks = "task-hooks"
}

/// Live activity states reported by Alma Hooks.
public enum AlmaState: String, Codable, Sendable {
    case running, completed, unknown, idle

    public var title: String {
        switch self {
        case .running: return "运行中"
        case .completed: return "已完成"
        case .unknown: return "未知"
        case .idle: return "空闲"
        }
    }
}

/// SSH remote host configuration owned by the built-in `codex-remote` plugin.
public struct RemoteTarget: Codable, Identifiable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var host: String
    public var sessionRoot: String
    public var botmuxRoot: String?
    public var botmuxEnabled: Bool

    public init(
        id: String, name: String, host: String, sessionRoot: String = "~/.codex",
        botmuxRoot: String? = nil, botmuxEnabled: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.sessionRoot = sessionRoot
        self.botmuxRoot = botmuxRoot
        self.botmuxEnabled = botmuxEnabled ?? (botmuxRoot != nil)
    }

    public var identityPrefix: String {
        let identity = SHA256.hash(data: Data((host + "\n" + sessionRoot).utf8)).map {
            String(format: "%02x", $0)
        }.joined()
        return "remote:" + identity + ":"
    }

    public func validate() throws {
        guard !id.isEmpty, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            name.count <= 100, host.count <= 255, sessionRoot.count <= 4096,
            sessionRoot.hasPrefix("/") || sessionRoot == "~" || sessionRoot.hasPrefix("~/"),
            host.range(of: "^[A-Za-z0-9_][A-Za-z0-9_.@:-]*$", options: .regularExpression) != nil,
            !sessionRoot.isEmpty,
            !sessionRoot.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw HuantaiError.invalidConfiguration("请填写名称、有效 SSH 主机和 Codex 数据目录。") }
        if botmuxEnabled, let root = botmuxRoot {
            guard root.count <= 4096, root.hasPrefix("/") || root == "~" || root.hasPrefix("~/"),
                !root.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            else { throw HuantaiError.invalidConfiguration("Botmux 数据目录需为远端绝对路径或 ~/ 路径。") }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, host, sessionRoot, botmuxRoot, botmuxEnabled
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        host = try values.decode(String.self, forKey: .host)
        sessionRoot = try values.decode(String.self, forKey: .sessionRoot)
        botmuxRoot = try values.decodeIfPresent(String.self, forKey: .botmuxRoot)
        botmuxEnabled = try values.decodeIfPresent(Bool.self, forKey: .botmuxEnabled) ?? true
    }
}
