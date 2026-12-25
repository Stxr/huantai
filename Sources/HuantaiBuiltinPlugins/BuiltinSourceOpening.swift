import AppKit
import Foundation
import HuantaiCore

/// Built-in URL builders and macOS application locators for the default bundled plugins.
extension SourceOpening {
    public static let deepSeekHarnessURL = "dsh://open"
    public static let orcaURL = "orca://open"

    public static func almaURL(sessionID: String) -> String? {
        guard !sessionID.isEmpty, sessionID.utf8.count <= 4096 - "alma://thread/".count,
            sessionID != ".", sessionID != "..",
            sessionID.range(of: "[^A-Za-z0-9._~-]", options: .regularExpression) == nil
        else { return nil }
        return "alma://thread/" + sessionID
    }

    public static func deepSeekHarnessURL(sessionID: String, dataDirectory: URL) -> String? {
        DeepSeekHarnessOpenTarget(sessionID: sessionID, dataDir: dataDirectory.path)?.urlString
    }

    public static func orcaURL(
        workspaceID: String, dataDirectory: URL, sessionID: String? = nil, terminalID: String? = nil
    ) -> String? {
        OrcaOpenTarget(
            workspaceID: workspaceID, dataDir: dataDirectory.path,
            sessionID: sessionID, terminalID: terminalID
        )?.urlString
    }

    public static func codexURL(sessionID: String, remoteHost: String? = nil) -> String? {
        guard UUID(uuidString: sessionID) != nil else { return nil }
        var components = URLComponents(string: "codex://threads/" + sessionID.lowercased())!
        if let remoteHost {
            guard !remoteHost.isEmpty,
                remoteHost.range(of: "^[A-Za-z0-9_][A-Za-z0-9_.@:-]*$", options: .regularExpression) != nil
            else { return nil }
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))
            guard let encodedHost = remoteHost.addingPercentEncoding(withAllowedCharacters: allowed) else {
                return nil
            }
            components.queryItems = [
                URLQueryItem(name: "hostId", value: "remote-ssh-discovered:" + encodedHost)
            ]
        }
        return components.url?.absoluteString
    }

    public static func feishuChatURL(chatID: String) -> String? {
        guard chatID.count <= 128,
            chatID.range(of: "^oc_[A-Za-z0-9]+$", options: .regularExpression) != nil
        else { return nil }
        var url = URLComponents(string: "lark://applink.feishu.cn/client/chat/open")!
        url.queryItems = [URLQueryItem(name: "openChatId", value: chatID)]
        return url.url?.absoluteString
    }

    public static func feishuThreadURL(chatID: String, threadID: String) -> String? {
        guard feishuChatURL(chatID: chatID) != nil, threadID.count <= 128,
            threadID.range(of: "^omt_[A-Za-z0-9_-]+$", options: .regularExpression) != nil
        else { return nil }
        var url = URLComponents(string: "lark://applink.feishu.cn/client/thread/open")!
        url.queryItems = [
            URLQueryItem(name: "open_chat_id", value: chatID),
            URLQueryItem(name: "open_thread_id", value: threadID),
            URLQueryItem(name: "openchatid", value: chatID),
            URLQueryItem(name: "openthreadid", value: threadID),
            URLQueryItem(name: "thread_position", value: "-1"),
        ]
        return url.url?.absoluteString
    }

    public static func feishuApplication(
        candidates: [URL] = [
            URL(fileURLWithPath: "/Applications/Lark.app"),
            URL(fileURLWithPath: "/Applications/Feishu.app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Lark.app"),
        ]
    ) -> URL? {
        let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.lark")
        return (candidates + [registered].compactMap { $0 }).first { candidate in
            guard let bundle = Bundle(url: candidate), bundle.bundleIdentifier == "com.electron.lark",
                let types = bundle.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]]
            else { return false }
            return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains("lark") == true }
        }
    }

    public static func codexApplication(
        candidates: [URL] = [
            URL(fileURLWithPath: "/Applications/Codex.app"),
            URL(fileURLWithPath: "/Applications/ChatGPT.app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Codex.app"),
        ]
    ) -> URL? {
        let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
        return (candidates + [registered].compactMap { $0 }).first { candidate in
            guard let bundle = Bundle(url: candidate), bundle.bundleIdentifier == "com.openai.codex",
                let types = bundle.infoDictionary?["CFBundleURLTypes"] as? [[String: Any]]
            else { return false }
            return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains("codex") == true }
        }
    }

    public static func deepSeekHarnessApplication(
        candidates: [URL] = [
            URL(fileURLWithPath: "/Applications/DeepSeek Harness.app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Applications/DeepSeek Harness.app"),
        ]
    ) -> URL? {
        let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.deepseek.dsh")
        return (candidates + [registered].compactMap { $0 }).first {
            Bundle(url: $0)?.bundleIdentifier == "com.deepseek.dsh"
        }
    }

    public static func orcaApplication(
        candidates: [URL] = [
            URL(fileURLWithPath: "/Applications/Orca.app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Orca.app"),
        ]
    ) -> URL? {
        let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.stablyai.orca")
        return (candidates + [registered].compactMap { $0 }).first {
            Bundle(url: $0)?.bundleIdentifier == "com.stablyai.orca"
        }
    }
}
