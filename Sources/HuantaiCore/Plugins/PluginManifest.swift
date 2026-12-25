import Foundation

/// Capabilities a Huantai plugin (built-in or external JS/TS) can provide.
public enum PluginCapability: String, Codable, CaseIterable, Sendable, Hashable {
    case quota
    case sessionSource
    case sessionEnricher
    case `extension`

    public var title: String {
        switch self {
        case .quota: return "额度 / Token Plan"
        case .sessionSource: return "会话来源"
        case .sessionEnricher: return "会话增强"
        case .extension: return "扩展功能"
        }
    }
}

public enum PluginOrigin: String, Codable, Sendable, Equatable {
    case builtin
    case external

    public var title: String {
        switch self {
        case .builtin: return "内置"
        case .external: return "外部"
        }
    }
}

/// Built-in plugin preset, modeled after Magpie's `essentials` vs `all` presets.
public enum PluginPreset: String, Codable, CaseIterable, Sendable {
    case essentials
    case all

    public var title: String {
        switch self {
        case .essentials: return "精简 (essentials)"
        case .all: return "全部 (all)"
        }
    }
}

public enum PluginOptionType: String, Codable, Sendable {
    case string
    case boolean
    case number
    case path
}

public struct PluginOptionField: Codable, Sendable, Equatable, Identifiable {
    public var key: String
    public var label: String
    public var type: PluginOptionType
    public var required: Bool
    public var secret: Bool
    public var defaultValue: JSONValue?
    public var description: String?

    public var id: String { key }

    public init(
        key: String,
        label: String,
        type: PluginOptionType = .string,
        required: Bool = false,
        secret: Bool = false,
        defaultValue: JSONValue? = nil,
        description: String? = nil
    ) {
        self.key = key
        self.label = label
        self.type = type
        self.required = required
        self.secret = secret
        self.defaultValue = defaultValue
        self.description = description
    }

    private enum CodingKeys: String, CodingKey {
        case key, label, type, required, secret
        case defaultValue = "default"
        case description
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? key
        type = try container.decodeIfPresent(PluginOptionType.self, forKey: .type) ?? .string
        required = try container.decodeIfPresent(Bool.self, forKey: .required) ?? false
        secret = try container.decodeIfPresent(Bool.self, forKey: .secret) ?? false
        defaultValue = try container.decodeIfPresent(JSONValue.self, forKey: .defaultValue)
        description = try container.decodeIfPresent(String.self, forKey: .description)
    }
}

/// Static declaration of any built-in or external plugin.
public struct PluginManifest: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var version: String
    public var description: String
    public var origin: PluginOrigin
    public var capabilities: [PluginCapability]
    public var openSchemes: [String]
    public var optionsSchema: [PluginOptionField]
    /// Default enabled state under `.essentials` and `.all` presets (built-in plugins).
    public var defaultEnabledInEssentials: Bool
    public var defaultEnabledInAll: Bool
    public var symbol: String

    public init(
        id: String,
        name: String,
        version: String = "1.0.0",
        description: String = "",
        origin: PluginOrigin = .builtin,
        capabilities: [PluginCapability],
        openSchemes: [String] = [],
        optionsSchema: [PluginOptionField] = [],
        defaultEnabledInEssentials: Bool = true,
        defaultEnabledInAll: Bool = true,
        symbol: String = "puzzlepiece.extension"
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.origin = origin
        self.capabilities = capabilities
        self.openSchemes = openSchemes
        self.optionsSchema = optionsSchema
        self.defaultEnabledInEssentials = defaultEnabledInEssentials
        self.defaultEnabledInAll = defaultEnabledInAll
        self.symbol = symbol
    }

    public func defaultEnabled(for preset: PluginPreset) -> Bool {
        switch preset {
        case .essentials: return defaultEnabledInEssentials
        case .all: return defaultEnabledInAll
        }
    }

    public static func isValidID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        return id.range(of: "^[a-z0-9][a-z0-9._-]*$", options: .regularExpression) != nil
    }
}

public enum ExternalPluginSourceType: String, Codable, Sendable, Equatable {
    case localFile
    case localDirectory
    case git
    case npm
}

/// Persisted installation metadata for an external JS/TS plugin.
public struct ExternalPluginRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var version: String
    public var description: String
    public var source: String
    public var sourceType: ExternalPluginSourceType
    public var installPath: String
    public var entry: String
    public var enabled: Bool
    public var capabilities: [PluginCapability]
    public var openSchemes: [String]
    public var optionsSchema: [PluginOptionField]
    public var options: [String: JSONValue]
    public var installedAt: Date

    public init(
        id: String,
        name: String,
        version: String = "0.1.0",
        description: String = "",
        source: String,
        sourceType: ExternalPluginSourceType,
        installPath: String,
        entry: String,
        enabled: Bool = true,
        capabilities: [PluginCapability],
        openSchemes: [String] = [],
        optionsSchema: [PluginOptionField] = [],
        options: [String: JSONValue] = [:],
        installedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.source = source
        self.sourceType = sourceType
        self.installPath = installPath
        self.entry = entry
        self.enabled = enabled
        self.capabilities = capabilities
        self.openSchemes = openSchemes
        self.optionsSchema = optionsSchema
        self.options = options
        self.installedAt = installedAt
    }

    public var manifest: PluginManifest {
        PluginManifest(
            id: id,
            name: name,
            version: version,
            description: description,
            origin: .external,
            capabilities: capabilities,
            openSchemes: openSchemes,
            optionsSchema: optionsSchema,
            defaultEnabledInEssentials: true,
            defaultEnabledInAll: true,
            symbol: capabilities.contains(.quota) ? "chart.bar.xaxis" : "puzzlepiece.extension")
    }

    public var resolvedEntryURL: URL {
        let base = URL(fileURLWithPath: installPath)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: installPath, isDirectory: &isDir), !isDir.boolValue {
            return base
        }
        return base.appendingPathComponent(entry)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, source, sourceType, installPath, entry,
            enabled, capabilities, openSchemes, optionsSchema, options, installedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? id
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? "0.1.0"
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        source = try container.decode(String.self, forKey: .source)
        sourceType = try container.decode(ExternalPluginSourceType.self, forKey: .sourceType)
        installPath = try container.decode(String.self, forKey: .installPath)
        entry = try container.decode(String.self, forKey: .entry)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        capabilities = try container.decodeIfPresent([PluginCapability].self, forKey: .capabilities) ?? []
        openSchemes = try container.decodeIfPresent([String].self, forKey: .openSchemes) ?? []
        optionsSchema = try container.decodeIfPresent([PluginOptionField].self, forKey: .optionsSchema) ?? []
        options = try container.decodeIfPresent([String: JSONValue].self, forKey: .options) ?? [:]
        installedAt = try container.decodeIfPresent(Date.self, forKey: .installedAt) ?? Date()
    }
}

/// Per-plugin override stored in `plugins.json`.
public struct PluginConfigEntry: Codable, Sendable, Equatable {
    public var enabled: Bool?
    public var options: [String: JSONValue]?

    public init(enabled: Bool? = nil, options: [String: JSONValue]? = nil) {
        self.enabled = enabled
        self.options = options
    }
}

/// Top-level `plugins.json` file stored inside `HUANTAI_HOME`.
public struct PluginConfigFile: Codable, Sendable, Equatable {
    public static let currentAPI = "1.0"

    public var api: String
    public var preset: PluginPreset
    public var builtins: [String: PluginConfigEntry]
    public var external: [ExternalPluginRecord]

    public init(
        api: String = PluginConfigFile.currentAPI,
        preset: PluginPreset = .all,
        builtins: [String: PluginConfigEntry] = [:],
        external: [ExternalPluginRecord] = []
    ) {
        self.api = api
        self.preset = preset
        self.builtins = builtins
        self.external = external
    }

    private enum CodingKeys: String, CodingKey {
        case api, preset, builtins, external
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        api = try container.decodeIfPresent(String.self, forKey: .api) ?? Self.currentAPI
        preset = try container.decodeIfPresent(PluginPreset.self, forKey: .preset) ?? .all
        builtins = try container.decodeIfPresent([String: PluginConfigEntry].self, forKey: .builtins) ?? [:]
        external = try container.decodeIfPresent([ExternalPluginRecord].self, forKey: .external) ?? []
    }
}

/// Structured dump output mirroring `magpie plugin dump [--json]`.
public struct PluginDumpItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var version: String
    public var origin: PluginOrigin
    public var capabilities: [PluginCapability]
    public var enabled: Bool
    public var enabledSource: String  // "config" | "preset" | "default" | "external"
    public var state: String  // "active" | "disabled" | "unavailable"
    public var options: [String: JSONValue]
    public var source: String?

    public init(
        id: String,
        name: String,
        version: String,
        origin: PluginOrigin,
        capabilities: [PluginCapability],
        enabled: Bool,
        enabledSource: String,
        state: String,
        options: [String: JSONValue] = [:],
        source: String? = nil
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.origin = origin
        self.capabilities = capabilities
        self.enabled = enabled
        self.enabledSource = enabledSource
        self.state = state
        self.options = options
        self.source = source
    }
}

public struct PluginDumpReport: Codable, Sendable, Equatable {
    public var file: String
    public var exists: Bool
    public var api: String
    public var preset: PluginPreset
    public var runtime: String?
    public var plugins: [PluginDumpItem]

    public init(
        file: String,
        exists: Bool,
        api: String,
        preset: PluginPreset,
        runtime: String?,
        plugins: [PluginDumpItem]
    ) {
        self.file = file
        self.exists = exists
        self.api = api
        self.preset = preset
        self.runtime = runtime
        self.plugins = plugins
    }
}

/// Type-safe JSON value for dynamic plugin options and JS/TS host marshaling.
public enum JSONValue: Codable, Sendable, Equatable, Hashable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([JSONValue])
    case object([String: JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .number(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        if case .string(let v) = self { return v }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let v) = self { return v }
        return nil
    }

    public var doubleValue: Double? {
        if case .number(let v) = self { return v }
        return nil
    }

    public var anyObject: Any {
        switch self {
        case .string(let v): return v
        case .number(let v): return v
        case .bool(let v): return v
        case .array(let v): return v.map(\.anyObject)
        case .object(let v): return v.mapValues(\.anyObject)
        case .null: return NSNull()
        }
    }
}
