import Foundation

/// Alma reloads hooks.json when it is atomically replaced.
struct AlmaHooks {
    static let events = [
        "thread.created", "thread.activated", "thread.deleted",
        "chat.message.willSend", "chat.message.didReceive",
        "tool.willExecute", "tool.didExecute", "tool.onError",
    ]
    let home: URL
    var file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        ".config/alma/hooks.json")
    var cli = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/ht")

    func sync(enabled: Bool) throws {
        typealias Object = [String: Any]
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: file.path)
        if !exists && !enabled { return }
        if enabled && !fm.isExecutableFile(atPath: cli.path) { throw CocoaError(.fileNoSuchFile) }
        let original = exists ? try Data(contentsOf: file) : Data("{}".utf8)
        guard var root = try JSONSerialization.jsonObject(with: original) as? Object,
            var hooks = (root["hooks"] ?? Object()) as? Object
        else { throw CocoaError(.fileReadCorruptFile) }
        func quote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let marker = " hook alma # huantai-alma-v1"
        let command = "HUANTAI_HOME=" + quote(home.path) + " " + quote(cli.path) + marker
        for name in Self.events {
            guard let groups = (hooks[name] ?? [Object]()) as? [Object] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var kept = groups.compactMap { group -> Object? in
                guard let entries = group["hooks"] as? [Object] else { return group }
                let other = entries.filter { !(($0["command"] as? String)?.hasSuffix(marker) ?? false) }
                if other.count == entries.count { return group }
                if other.isEmpty { return nil }
                var copy = group
                copy["hooks"] = other
                return copy
            }
            if enabled { kept.append(["matcher": ".*", "hooks": [["command": command, "timeout": 2000]]]) }
            if !kept.isEmpty {
                hooks[name] = kept
            } else if !groups.isEmpty {
                hooks.removeValue(forKey: name)
            }
        }
        if NSDictionary(dictionary: hooks).isEqual(root["hooks"] ?? Object()) { return }
        root["hooks"] = hooks
        let updated = try JSONSerialization.data(
            withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if exists, try Data(contentsOf: file) != original { throw CocoaError(.fileWriteFileExists) }
        try updated.write(to: file, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
