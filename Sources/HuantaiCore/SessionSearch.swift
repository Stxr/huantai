import Foundation

public struct SessionSearchResult: Sendable {
    public var matchingIDs: Set<String> = []
    public var warnings: [String] = []
    public init(matchingIDs: Set<String> = [], warnings: [String] = []) {
        self.matchingIDs = matchingIDs
        self.warnings = warnings
    }

    public mutating func merge(_ other: SessionSearchResult) {
        matchingIDs.formUnion(other.matchingIDs)
        warnings += other.warnings
    }
}

extension SessionStore {
    /// Search complete histories on demand across all active SessionSourcePlugins (built-in & external).
    /// Only matching IDs leave this operation; conversation bodies never enter `index.json`.
    public func search(
        query: String, isCancelled: @escaping @Sendable () -> Bool = { false },
        update: (SessionSearchResult) -> Void = { _ in }
    ) -> SessionSearchResult {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return SessionSearchResult() }
        var result = SessionSearchResult()
        do {
            let pluginConfig = try pluginConfig()
            let plugins = pluginRegistry.activeSessionSourcePlugins(config: pluginConfig, host: pluginHost)
            for plugin in plugins {
                if isCancelled() { return result }
                let context = makePluginContext(for: plugin.manifest, pluginConfig: pluginConfig)
                do {
                    let found = try plugin.searchSessions(
                        query: term, context: context, isCancelled: isCancelled)
                    result.merge(found)
                } catch {
                    if !isCancelled() {
                        result.warnings.append("\(plugin.manifest.name) 正文搜索失败：\(error.localizedDescription)")
                    }
                }
                update(result)
            }
        } catch {
            result.warnings.append(error.localizedDescription)
        }
        return result
    }
}
