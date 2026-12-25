import Darwin
import Foundation

/// Persists `plugins.json` inside `HUANTAI_HOME`.
public final class PluginConfigurationStore: @unchecked Sendable {
    public let dataDirectory: URL
    public var fileURL: URL { dataDirectory.appendingPathComponent("plugins.json") }
    public var pluginsDirectory: URL { dataDirectory.appendingPathComponent("plugins", isDirectory: true) }
    private let fileManager = FileManager.default
    private let mutex = NSLock()

    public init(dataDirectory: URL) {
        self.dataDirectory = dataDirectory
    }

    public func fileExists() -> Bool {
        fileManager.fileExists(atPath: fileURL.path)
    }

    public func load() throws -> PluginConfigFile {
        try withLock {
            if fileManager.fileExists(atPath: fileURL.path) {
                let data = try Data(contentsOf: fileURL)
                return try HuantaiJSON.decoder().decode(PluginConfigFile.self, from: data)
            }
            return PluginConfigFile(preset: .all)
        }
    }

    public func save(_ config: PluginConfigFile) throws {
        try withLock {
            try fileManager.createDirectory(
                at: dataDirectory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let data = try HuantaiJSON.encoder().encode(config)
            try data.write(to: fileURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
    }

    @discardableResult
    public func mutate(_ update: (inout PluginConfigFile) throws -> Void) throws -> PluginConfigFile {
        try withLock {
            var config: PluginConfigFile
            if fileManager.fileExists(atPath: fileURL.path) {
                let data = try Data(contentsOf: fileURL)
                config = try HuantaiJSON.decoder().decode(PluginConfigFile.self, from: data)
            } else {
                config = PluginConfigFile(preset: .all)
            }
            try update(&config)
            try fileManager.createDirectory(
                at: dataDirectory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            let data = try HuantaiJSON.encoder().encode(config)
            try data.write(to: fileURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return config
        }
    }

    private func withLock<T>(_ action: () throws -> T) throws -> T {
        mutex.lock()
        defer { mutex.unlock() }
        try fileManager.createDirectory(
            at: dataDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let lockPath = dataDirectory.appendingPathComponent("plugins.lock").path
        let descriptor = Darwin.open(lockPath, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            throw HuantaiError.sourceUnavailable("无法写入换台插件配置目录")
        }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else {
            throw HuantaiError.sourceUnavailable("无法锁定换台插件配置")
        }
        defer { flock(descriptor, LOCK_UN) }
        return try action()
    }
}

extension PluginConfigFile {
    /// Resolves whether a built-in plugin is enabled and where that decision came from ("config" | "preset" | "default").
    public func resolveBuiltinEnabled(for manifest: PluginManifest) -> (enabled: Bool, source: String) {
        if let explicit = builtins[manifest.id]?.enabled {
            return (explicit, "config")
        }
        let presetValue = manifest.defaultEnabled(for: preset)
        let defaultValue = manifest.defaultEnabled(for: .all)
        return (presetValue, presetValue == defaultValue ? "default" : "preset")
    }

    public func resolvedOptions(for manifest: PluginManifest) -> [String: JSONValue] {
        var merged: [String: JSONValue] = [:]
        for field in manifest.optionsSchema {
            if let value = field.defaultValue {
                merged[field.key] = value
            }
        }
        if manifest.origin == .builtin {
            if let overrides = builtins[manifest.id]?.options {
                for (key, value) in overrides { merged[key] = value }
            }
        } else if let record = external.first(where: { $0.id == manifest.id }) {
            for (key, value) in record.options { merged[key] = value }
        }
        return merged
    }

    public func isPluginEnabled(_ manifest: PluginManifest) -> Bool {
        switch manifest.origin {
        case .builtin:
            return resolveBuiltinEnabled(for: manifest).enabled
        case .external:
            return external.first(where: { $0.id == manifest.id })?.enabled ?? false
        }
    }
}
