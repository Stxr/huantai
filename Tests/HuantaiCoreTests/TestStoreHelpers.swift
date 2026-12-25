import Foundation

@testable import HuantaiBuiltinPlugins
@testable import HuantaiCore

/// Test-only helper constructing a `SessionStore` with custom built-in plugin directories.
func makeBuiltinStore(
    dataDirectory: URL,
    codexDirectory: URL? = nil,
    botmuxDirectory: URL? = nil,
    deepSeekHarnessDirectory: URL? = nil,
    orcaDirectory: URL? = nil
) -> SessionStore {
    let registry = BuiltinPlugins.makeDefaultRegistry(
        codexDirectory: codexDirectory,
        botmuxDirectory: botmuxDirectory,
        deepSeekHarnessDirectory: deepSeekHarnessDirectory,
        orcaDirectory: orcaDirectory)
    return SessionStore(dataDirectory: dataDirectory, registry: registry)
}

/// Test-only stub QuotaProviderPlugin for deterministic refresh/merge testing.
struct StubQuotaPlugin: QuotaProviderPlugin {
    let manifest: PluginManifest
    let handler: @Sendable (PluginContext) throws -> QuotaProviderSnapshot

    init(
        id: String, name: String,
        handler: @escaping @Sendable (PluginContext) throws -> QuotaProviderSnapshot
    ) {
        self.manifest = PluginManifest(id: id, name: name, origin: .builtin, capabilities: [.quota])
        self.handler = handler
    }

    func fetchQuota(context: PluginContext) throws -> QuotaProviderSnapshot {
        try handler(context)
    }
}
