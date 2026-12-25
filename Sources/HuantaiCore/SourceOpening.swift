import Foundation

/// Plugin-driven session link validation and opening.
/// Every URL scheme is owned and validated by whichever plugin declares it in `PluginRegistry`.
public enum SourceOpening {
    public static func validatedOpenURL(
        _ string: String,
        registry: PluginRegistry = .makeDefault(),
        config: PluginConfigFile = PluginConfigFile(),
        context: PluginContext? = nil
    ) -> String? {
        registry.validateOpenURL(string, config: config, context: context)
    }

    public static func open(
        _ url: URL,
        registry: PluginRegistry = .makeDefault(),
        config: PluginConfigFile = PluginConfigFile(),
        context: PluginContext? = nil,
        completion: @escaping @Sendable (Error?) -> Void
    ) {
        guard let validated = registry.validateOpenURL(url.absoluteString, config: config, context: context),
            let safeURL = URL(string: validated)
        else {
            completion(HuantaiError.invalidOpenURL)
            return
        }
        registry.openURL(safeURL, config: config, context: context, completion: completion)
    }

    public static func open(_ url: URL, completion: @escaping @Sendable (Error?) -> Void) {
        open(url, registry: .makeDefault(), config: PluginConfigFile(), context: nil, completion: completion)
    }
}
