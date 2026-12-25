import Foundation
import HuantaiCore

/// Registers all default built-in Huantai plugins into `PluginRegistry`.
/// Call `BuiltinPlugins.installAsDefault()` once at process startup (App / CLI / Tests).
public enum BuiltinPlugins {
    private static let lock = NSLock()
    private static var installed = false

    public static func installAsDefault() {
        lock.lock()
        defer { lock.unlock() }
        guard !installed else { return }
        PluginRegistry.setDefaultBuiltinBuilder { registry in
            registerAll(into: registry)
        }
        installed = true
    }

    public static func registerAll(
        into registry: PluginRegistry,
        codexDirectory: URL? = nil,
        botmuxDirectory: URL? = nil,
        deepSeekHarnessDirectory: URL? = nil,
        orcaDirectory: URL? = nil
    ) {
        registry.register(CodexSessionPlugin(defaultDirectory: codexDirectory))
        registry.register(BotmuxSessionPlugin(defaultDirectory: botmuxDirectory))
        registry.register(DeepSeekHarnessPlugin(defaultDirectory: deepSeekHarnessDirectory))
        registry.register(OrcaSessionPlugin(defaultDirectory: orcaDirectory))
        registry.register(CodexRemoteSessionPlugin())
        registry.register(AlmaSessionPlugin())
        registry.register(CodexQuotaPlugin())
        registry.register(AgyQuotaPlugin())
        registry.register(BuiltinExtensionPlugins.localWeb)
        registry.register(BuiltinExtensionPlugins.feishuBot)
        registry.register(BuiltinExtensionPlugins.taskHooks)
    }

    public static func makeDefaultRegistry(
        codexDirectory: URL? = nil,
        botmuxDirectory: URL? = nil,
        deepSeekHarnessDirectory: URL? = nil,
        orcaDirectory: URL? = nil
    ) -> PluginRegistry {
        let registry = PluginRegistry()
        registerAll(
            into: registry,
            codexDirectory: codexDirectory,
            botmuxDirectory: botmuxDirectory,
            deepSeekHarnessDirectory: deepSeekHarnessDirectory,
            orcaDirectory: orcaDirectory)
        return registry
    }
}
