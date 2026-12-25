import AppKit
import Foundation
import HuantaiBuiltinPlugins
import HuantaiCore
import HuantaiWeb
import SwiftUI

enum PopoverPage { case sessions, settings }

struct LocalSourcePluginInfo: Identifiable, Equatable {
    var id: String
    var name: String
    var symbol: String
    var enabled: Bool
    var supportsDirectoryPicker: Bool
}

final class AppModel: ObservableObject {
    static let scanInterval: TimeInterval = 5
    private static let shortcutSchemaVersion = 4
    let loginItem: LoginItemManager
    let taskHook: TaskHookManager
    let feishuBot: FeishuBotManager
    let isTestEnvironment = ProcessInfo.processInfo.environment["HUANTAI_TEST_MODE"] == "1"
    @Published var snapshot = IndexSnapshot(
        sessions: [], usage: UsageSummary(), sources: [], updatedAt: Date())
    {
        didSet {
            if isSearchingSessions && Set(oldValue.sessions.map(\.id)) != Set(snapshot.sessions.map(\.id)) {
                searchController.update(query: sessionQuery)
            }
        }
    }
    @Published var refreshing = false
    @Published var notice: String?
    @Published var webReady = false
    @Published private(set) var appearance: String
    @Published private(set) var menuBarIconMode: MenuBarIconMode
    @Published private(set) var menuBarQuotaSelection: QuotaTrackSelection
    @Published private(set) var usagePanelProviderID: String
    @Published private(set) var pluginDump: PluginDumpReport
    @Published private(set) var pluginBusy = false
    @Published private(set) var balanceLastDay: Date?
    @Published private(set) var remoteTargets: [RemoteTarget] = []
    @Published private(set) var favoritesOnly: Bool
    @Published private(set) var sessionRecency: SessionRecency
    @Published var sessionQuery = "" {
        didSet {
            if sessionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
                != oldValue.trimmingCharacters(in: .whitespacesAndNewlines)
            {
                searchController.update(query: sessionQuery)
            }
        }
    }
    @Published private(set) var searchState = SessionSearchState()
    private lazy var searchController = SessionSearchController(
        search: { [store] query, cancelled, update in
            store.search(query: query, isCancelled: cancelled, update: update)
        }, changed: { [weak self] in self?.searchState = $0 })
    @Published private(set) var shortcuts: [ShortcutAction: ShortcutBinding]
    @Published private(set) var shortcutStatus = "全局快捷键尚未启用"
    @Published private(set) var recordingAction: ShortcutAction?
    @Published private(set) var shortcutMigrationWarning: String?
    @Published private(set) var navigation = SessionNavigation()
    @Published private(set) var page = PopoverPage.sessions
    @Published private(set) var showsCompleted = false
    @Published private(set) var toast: SessionToast?
    @Published private(set) var savingSourceConfiguration = false
    var onSettingsRequested: (() -> Void)?
    var onPopoverToggleRequested: (() -> Void)?
    var onShortcutConfiguration: (([ShortcutAction: ShortcutBinding]) throws -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?
    private let openSource: (URL, @escaping @Sendable (Error?) -> Void) -> Void
    private enum OpenRequest {
        case direct(String)
        case shortcut(SessionNavigationAction)
        case afterCompletion(String)
        case undoCompletion
        case afterUndoCompletion(String)
    }
    private enum CompletionRequest {
        case manual(Bool)
        case shortcut
        case undo

        var value: Bool {
            if case .manual(let value) = self { return value }
            return !isUndo
        }

        var advancesToNext: Bool {
            if case .shortcut = self { return true }
            return false
        }

        var isUndo: Bool {
            if case .undo = self { return true }
            return false
        }
    }
    private var openRequests: [OpenRequest] = []
    private var openingSession = false
    private let preferences: UserDefaults
    private let store: SessionStore
    private let uptime: () -> TimeInterval
    private var completionWindow: CompletionWindow?
    private var completionHistory: [String] = []
    private let queue = DispatchQueue(label: "huantai.app-index", qos: .utility)
    private let usageQueue = DispatchQueue(label: "huantai.account-usage", qos: .utility)
    private var server: LocalWebServer?
    private var timer: Timer?
    private var usageTimer: Timer?
    private var almaWatcher: AlmaActivityWatcher?
    private var orcaWatcher: OrcaActivityWatcher?
    private var pendingOrcaRefresh = false
    private var pendingFullRefresh = false
    private var resolvingFreshFirst = false
    private var usageRefreshing = false
    private let servicesEnabled: Bool

    init(
        startServices: Bool = true, preferences: UserDefaults = .standard,
        openSource: ((URL, @escaping @Sendable (Error?) -> Void) -> Void)? = nil,
        store: SessionStore? = nil,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        loginItem: LoginItemManager = LoginItemManager()
    ) {
        BuiltinPlugins.installAsDefault()
        let resolvedStore = store ?? SessionStore()
        self.loginItem = loginItem
        self.preferences = preferences
        self.openSource =
            openSource ?? { url, completion in
                resolvedStore.openSessionURL(url, completion: completion)
            }
        self.store = resolvedStore
        self.pluginDump =
            (try? resolvedStore.pluginDump())
            ?? PluginDumpReport(
                file: resolvedStore.pluginConfigStore.fileURL.path, exists: false,
                api: PluginConfigFile.currentAPI, preset: .all, runtime: nil, plugins: [])
        self.remoteTargets = CodexRemoteSessionPlugin.targets(in: resolvedStore)
        if startServices {
            snapshot =
                resolvedStore.cachedSnapshot()
                ?? IndexSnapshot(
                    sessions: [], usage: resolvedStore.cachedUsage(), sources: [], updatedAt: Date())
        }
        let feishuPluginActive = resolvedStore.isExtensionEnabled(id: BuiltinPluginID.feishuBot)
        feishuBot = FeishuBotManager(
            store: resolvedStore,
            startServices: startServices && feishuPluginActive
                && ProcessInfo.processInfo.environment["HUANTAI_TEST_MODE"] != "1")
        let taskHooksPluginActive = resolvedStore.isExtensionEnabled(id: BuiltinPluginID.taskHooks)
        let initialCodexHome: URL? =
            resolvedStore.isPluginEnabled(id: BuiltinPluginID.codex)
            ? URL(
                fileURLWithPath: Self.resolvePluginDirectory(id: BuiltinPluginID.codex, in: resolvedStore),
                isDirectory: true)
            : nil
        let initialDSHHome: URL? =
            resolvedStore.isPluginEnabled(id: BuiltinPluginID.deepSeekHarness)
            ? URL(
                fileURLWithPath: Self.resolvePluginDirectory(
                    id: BuiltinPluginID.deepSeekHarness, in: resolvedStore), isDirectory: true)
            : nil
        taskHook = TaskHookManager(
            dataDirectory: resolvedStore.dataDirectory,
            sources: TaskHookSources(codexHome: initialCodexHome, deepSeekHarnessHome: initialDSHHome),
            startServices: startServices && taskHooksPluginActive)
        self.uptime = uptime
        let saved = preferences.string(forKey: "appearance") ?? "system"
        appearance = ["system", "light", "dark"].contains(saved) ? saved : "system"
        menuBarIconMode =
            preferences.string(forKey: "menuBarIconMode")
            .flatMap(MenuBarIconMode.init(rawValue:)) ?? .daily
        menuBarQuotaSelection =
            preferences.string(forKey: "menuBarQuotaSource")
            .flatMap(QuotaTrackSelection.init(rawValue:))
            ?? QuotaTrackSelection(pluginID: BuiltinPluginID.codexQuota, trackID: "default")
        usagePanelProviderID =
            preferences.string(forKey: "usagePanelTab") ?? BuiltinPluginID.codexQuota
        balanceLastDay = QuotaBalanceBudget.lastDay(in: preferences)
        favoritesOnly =
            preferences.object(forKey: "favoritesOnly") == nil
            ? true : preferences.bool(forKey: "favoritesOnly")
        sessionRecency =
            preferences.string(forKey: "sessionRecency")
            .flatMap(SessionRecency.init(rawValue:)) ?? .all
        if let data = preferences.data(forKey: "sessionShortcuts"),
            var saved = try? JSONDecoder().decode(
                [ShortcutAction: ShortcutBinding].self, from: data),
            (try? ShortcutBinding.validate(saved)) != nil
        {
            // Each schema only adds its new actions, preserving earlier intentional disables.
            let version = preferences.integer(forKey: "shortcutSchemaVersion")
            if version < Self.shortcutSchemaVersion {
                let additions: [ShortcutAction] =
                    (version < 2 ? [.showPopover] : [])
                    + (version < 3 ? [.completeCurrent] : []) + [.undoCompletion]
                for action in additions where saved[action] == nil {
                    guard let binding = ShortcutBinding.defaults[action] else { continue }
                    if saved.values.contains(where: { $0.identity == binding.identity }) {
                        shortcutMigrationWarning = "默认\(action.title)快捷键与已有键位重复。原键位已保留，请在设置中选择其他组合。"
                    } else {
                        saved[action] = binding
                    }
                }
                if let migrated = try? JSONEncoder().encode(saved) {
                    preferences.set(migrated, forKey: "sessionShortcuts")
                    preferences.set(Self.shortcutSchemaVersion, forKey: "shortcutSchemaVersion")
                }
            }
            shortcuts = saved
        } else {
            shortcuts = ShortcutBinding.defaults
        }
        servicesEnabled = startServices
        guard startServices else { return }
        taskHook.onTaskStateChanged = { [weak self] _, _ in
            self?.refreshImmediately()
        }
        let watcher = OrcaActivityWatcher { [weak self] in
            DispatchQueue.main.async { self?.refreshOrca() }
        }
        orcaWatcher = watcher
        if resolvedStore.isPluginEnabled(id: BuiltinPluginID.alma) && !isTestEnvironment {
            do { try AlmaHooks(home: resolvedStore.dataDirectory).sync(enabled: true) } catch {
                notice = "Alma Hooks 注册失败：\(error.localizedDescription)"
            }
        }
        updateSourceWatchers()
        refresh()
        if !isTestEnvironment { refreshUsage() }
        if resolvedStore.isExtensionEnabled(id: BuiltinPluginID.localWeb) {
            startLocalWebServer()
        }
        let scanTimer = Timer(timeInterval: Self.scanInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(scanTimer, forMode: .common)
        timer = scanTimer
        usageTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            guard self?.isTestEnvironment == false else { return }
            self?.refreshUsage()
        }
    }

    func setAppearance(_ value: String) {
        guard ["system", "light", "dark"].contains(value) else { return }
        preferences.set(value, forKey: "appearance")
        appearance = value
    }

    func setMenuBarIconMode(_ value: MenuBarIconMode) {
        preferences.set(value.rawValue, forKey: "menuBarIconMode")
        menuBarIconMode = value
    }

    func setMenuBarQuotaSelection(_ value: QuotaTrackSelection) {
        preferences.set(value.rawValue, forKey: "menuBarQuotaSource")
        menuBarQuotaSelection = value
    }

    func setUsagePanelProviderID(_ id: String) {
        preferences.set(id, forKey: "usagePanelTab")
        usagePanelProviderID = id
    }

    /// Active quota provider tabs rendered in the popover switcher (built-in + external Token Plans).
    var activeQuotaProviderTabs: [(id: String, name: String)] {
        var result: [(id: String, name: String)] = []
        for item in pluginDump.plugins where item.enabled && item.capabilities.contains(.quota) {
            result.append((item.id, item.name))
        }
        for provider in snapshot.usage.providers
        where !result.contains(where: { $0.id == provider.pluginID }) {
            result.append((provider.pluginID, provider.name))
        }
        return result
    }

    /// All trackable menu-bar quota options across built-in and external Token Plan plugins.
    var availableMenuBarQuotaOptions:
        [(selection: QuotaTrackSelection, title: String, subtitle: String, symbol: String)]
    {
        var options: [(selection: QuotaTrackSelection, title: String, subtitle: String, symbol: String)] = []
        let activeQuotaItems = pluginDump.plugins.filter { $0.enabled && $0.capabilities.contains(.quota) }
        for item in activeQuotaItems {
            let symbol =
                item.origin == .external
                ? "puzzlepiece.extension"
                : (item.id == BuiltinPluginID.codexQuota ? "terminal" : "sparkles")
            if let provider = snapshot.usage.provider(id: item.id), !provider.tracks.isEmpty {
                for track in provider.tracks {
                    let sel = QuotaTrackSelection(pluginID: item.id, trackID: track.id)
                    let title =
                        provider.tracks.count <= 1 && (track.id == "default" || track.name == provider.name)
                        ? provider.name : "\(provider.name) · \(track.name)"
                    options.append((sel, title, track.subtitle ?? "跟踪「\(item.name)」额度", symbol))
                }
            } else if item.id == BuiltinPluginID.agyQuota {
                options.append(
                    (
                        QuotaTrackSelection(pluginID: BuiltinPluginID.agyQuota, trackID: "gemini"),
                        "AGY · Gemini", "跟踪 AGY Gemini 模型组周额度", "sparkles"
                    ))
                options.append(
                    (
                        QuotaTrackSelection(pluginID: BuiltinPluginID.agyQuota, trackID: "claude-gpt"),
                        "AGY · Claude & GPT", "跟踪 AGY Claude & GPT 模型组周额度", "sparkles"
                    ))
            } else {
                let sel = QuotaTrackSelection(pluginID: item.id, trackID: "default")
                options.append((sel, item.name, "跟踪「\(item.name)」额度", symbol))
            }
        }
        return options
    }

    func isExtensionPluginEnabled(_ id: String) -> Bool {
        pluginDump.plugins.first(where: { $0.id == id })?.enabled
            ?? store.isExtensionEnabled(id: id)
    }

    private func startLocalWebServer() {
        queue.async { [weak self] in
            guard let self, self.server == nil else { return }
            let server = LocalWebServer(store: self.store)
            do {
                try server.start()
                self.server = server
                DispatchQueue.main.async { self.webReady = true }
            } catch {
                DispatchQueue.main.async { self.notice = error.localizedDescription }
            }
        }
    }

    private func stopLocalWebServer() {
        queue.async { [weak self] in
            guard let self else { return }
            self.server?.stop()
            self.server = nil
            DispatchQueue.main.async { self.webReady = false }
        }
    }

    // MARK: - Plugin Management Actions

    func reloadPluginDump() {
        if let report = try? store.pluginDump() {
            pluginDump = report
        }
    }

    func setPluginEnabled(id: String, enabled: Bool) {
        guard !pluginBusy else { return }
        pluginBusy = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let manageAlma = id == BuiltinPluginID.alma && self.servicesEnabled && !self.isTestEnvironment
                if manageAlma { try AlmaHooks(home: self.store.dataDirectory).sync(enabled: enabled) }
                _ = try self.store.setPluginEnabled(id: id, enabled: enabled)
                let report = try self.store.pluginDump()
                let snapshot =
                    try id == BuiltinPluginID.alma
                    ? self.store.refreshPlugin(id: BuiltinPluginID.alma, fallbackToFull: false)
                    : self.store.refresh()
                DispatchQueue.main.async {
                    self.pluginDump = report
                    self.snapshot = snapshot
                    self.taskHook.updateSources(self.taskHookSources)
                    self.updateSourceWatchers()
                    if id == BuiltinPluginID.localWeb, self.servicesEnabled {
                        if enabled { self.startLocalWebServer() } else { self.stopLocalWebServer() }
                    }
                    self.notice = nil
                    self.pluginBusy = false
                    if report.plugins.first(where: { $0.id == id })?.capabilities.contains(.quota) == true {
                        self.refreshUsage()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.notice = "插件开关保存失败：\(error.localizedDescription)"
                    self.pluginBusy = false
                }
            }
        }
    }

    func setPluginPreset(_ preset: PluginPreset) {
        guard !pluginBusy else { return }
        pluginBusy = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                _ = try self.store.setPluginPreset(preset)
                let report = try self.store.pluginDump()
                let snapshot = try self.store.refresh()
                let webEnabled = self.store.isExtensionEnabled(id: BuiltinPluginID.localWeb)
                DispatchQueue.main.async {
                    self.pluginDump = report
                    self.snapshot = snapshot
                    self.taskHook.updateSources(self.taskHookSources)
                    self.updateSourceWatchers()
                    if self.servicesEnabled {
                        if webEnabled { self.startLocalWebServer() } else { self.stopLocalWebServer() }
                    }
                    self.notice = "已切换内置插件预设为 \(preset.title)"
                    self.pluginBusy = false
                    self.refreshUsage()
                }
            } catch {
                DispatchQueue.main.async {
                    self.notice = "切换预设失败：\(error.localizedDescription)"
                    self.pluginBusy = false
                }
            }
        }
    }

    func installExternalPlugin(specifier: String) {
        let trimmed = specifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !pluginBusy else { return }
        pluginBusy = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let record = try self.store.installExternalPlugin(specifier: trimmed)
                let report = try self.store.pluginDump()
                let snapshot = try self.store.refresh()
                DispatchQueue.main.async {
                    self.pluginDump = report
                    self.snapshot = snapshot
                    self.notice = "已安装插件 \(record.name)（\(record.id)）"
                    self.pluginBusy = false
                    if record.capabilities.contains(.quota) {
                        self.setUsagePanelProviderID(record.id)
                        self.refreshUsage()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.notice = "插件安装失败：\(error.localizedDescription)"
                    self.pluginBusy = false
                }
            }
        }
    }

    func chooseAndInstallExternalPlugin() {
        let panel = NSOpenPanel()
        panel.title = "选择 JS/TS 插件文件或插件目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            installExternalPlugin(specifier: url.path)
        }
    }

    func removeExternalPlugin(id: String) {
        guard !pluginBusy else { return }
        pluginBusy = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try self.store.removeExternalPlugin(id: id)
                let report = try self.store.pluginDump()
                let snapshot = try self.store.refresh()
                DispatchQueue.main.async {
                    self.pluginDump = report
                    self.snapshot = snapshot
                    if self.usagePanelProviderID == id {
                        self.setUsagePanelProviderID(BuiltinPluginID.codexQuota)
                    }
                    if self.menuBarQuotaSelection.pluginID == id {
                        self.setMenuBarQuotaSelection(
                            QuotaTrackSelection(pluginID: BuiltinPluginID.codexQuota, trackID: "default"))
                    }
                    self.notice = "已移除插件 \(id)"
                    self.pluginBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.notice = "移除插件失败：\(error.localizedDescription)"
                    self.pluginBusy = false
                }
            }
        }
    }

    func setPluginOptions(id: String, jsonText: String) {
        guard !pluginBusy else { return }
        let trimmed = jsonText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed: [String: JSONValue]?
        if trimmed.isEmpty || trimmed == "{}" {
            parsed = nil
        } else {
            guard let data = trimmed.data(using: .utf8),
                let object = try? JSONDecoder().decode([String: JSONValue].self, from: data)
            else {
                notice = "插件配置必须为合法 JSON 对象，例如 {\"endpoint\":\"https://...\"}"
                return
            }
            parsed = object
        }
        pluginBusy = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                _ = try self.store.setPluginOptions(id: id, options: parsed)
                let report = try self.store.pluginDump()
                DispatchQueue.main.async {
                    self.pluginDump = report
                    self.notice = "已保存插件 \(id) 配置"
                    self.pluginBusy = false
                    self.refreshUsage()
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async {
                    self.notice = "保存插件配置失败：\(error.localizedDescription)"
                    self.pluginBusy = false
                }
            }
        }
    }

    func testPlugin(id: String) {
        guard !pluginBusy else { return }
        pluginBusy = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let result = try self.store.testPlugin(id: id)
                var parts: [String] = [
                    "\(result.name) 测试通过（\(String(format: "%.0f", result.durationMilliseconds)) ms）"
                ]
                if let quota = result.quota {
                    parts.append("\(quota.tracks.count) 个额度轨道 · \(quota.status)")
                }
                if let count = result.sessionCount {
                    parts.append("\(count) 个会话")
                }
                DispatchQueue.main.async {
                    self.notice = parts.joined(separator: " · ")
                    self.pluginBusy = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.notice = "插件测试失败：\(error.localizedDescription)"
                    self.pluginBusy = false
                }
            }
        }
    }

    func openPluginsFolder() {
        let dir = store.pluginConfigStore.pluginsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func setBalanceLastDay(_ day: Date?) {
        QuotaBalanceBudget.setLastDay(day, in: preferences)
        balanceLastDay = day
    }

    var isSearchingSessions: Bool {
        !sessionQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var visibleSessions: [SessionRecord] {
        filteredSessions(includeCompleted: isSearchingSessions || showsCompleted)
            .filter { isSearchingSessions || !showsCompleted || $0.isCompleted }
    }

    private var navigableSessions: [SessionRecord] { filteredSessions(includeCompleted: false) }

    private func filteredSessions(includeCompleted: Bool) -> [SessionRecord] {
        let term = sessionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return snapshot.filteredSessions(
            favoritesOnly: !isSearchingSessions && favoritesOnly,
            includeCompleted: includeCompleted
        )
        .filter { session in
            if term.isEmpty { return sessionRecency.includes(session) }
            return session.title.localizedCaseInsensitiveContains(term)
                || session.cwd.localizedCaseInsensitiveContains(term)
                || (searchState.query == term && searchState.result.matchingIDs.contains(session.id))
        }
    }

    func setSessionRecency(_ value: SessionRecency) {
        preferences.set(value.rawValue, forKey: "sessionRecency")
        sessionRecency = value
    }

    func setShowsCompleted(_ value: Bool) { showsCompleted = value }

    func setFavoritesOnly(_ value: Bool) {
        preferences.set(value, forKey: "favoritesOnly")
        favoritesOnly = value
    }

    func showSettings() {
        loginItem.refresh()
        page = .settings
        onSettingsRequested?()
    }

    var taskHookSources: TaskHookSources {
        let codexHome: URL? =
            store.isPluginEnabled(id: BuiltinPluginID.codex)
            ? URL(fileURLWithPath: pluginDirectoryPath(id: BuiltinPluginID.codex), isDirectory: true)
            : nil
        let dshHome: URL? =
            store.isPluginEnabled(id: BuiltinPluginID.deepSeekHarness)
            ? URL(
                fileURLWithPath: pluginDirectoryPath(id: BuiltinPluginID.deepSeekHarness), isDirectory: true)
            : nil
        return TaskHookSources(codexHome: codexHome, deepSeekHarnessHome: dshHome)
    }

    var configurableLocalSourcePlugins: [LocalSourcePluginInfo] {
        let orderedIDs = [
            BuiltinPluginID.codex,
            BuiltinPluginID.deepSeekHarness,
            BuiltinPluginID.orca,
            BuiltinPluginID.alma,
        ]
        return orderedIDs.compactMap { id -> LocalSourcePluginInfo? in
            guard let item = pluginDump.plugins.first(where: { $0.id == id }) else { return nil }
            let symbol = store.pluginRegistry.builtin(id: id)?.manifest.symbol ?? "terminal"
            return LocalSourcePluginInfo(
                id: id,
                name: item.name,
                symbol: symbol,
                enabled: item.enabled,
                supportsDirectoryPicker: id != BuiltinPluginID.alma)
        }
    }

    static func resolvePluginDirectory(id: String, in store: SessionStore) -> String {
        if let custom = (try? store.pluginOptions(id: id))?["home"]?.stringValue, !custom.isEmpty {
            return (custom as NSString).expandingTildeInPath
        }
        switch id {
        case BuiltinPluginID.codex:
            return
                ((store.pluginRegistry.builtin(id: id) as? CodexSessionPlugin)?.defaultDirectory
                ?? CodexSessionPlugin.defaultRoot()).path
        case BuiltinPluginID.botmux:
            return
                ((store.pluginRegistry.builtin(id: id) as? BotmuxSessionPlugin)?.defaultDirectory
                ?? BotmuxSessionPlugin.defaultRoot()).path
        case BuiltinPluginID.deepSeekHarness:
            return
                ((store.pluginRegistry.builtin(id: id) as? DeepSeekHarnessPlugin)?.defaultDirectory
                ?? DeepSeekHarnessPlugin.defaultRoot()).path
        case BuiltinPluginID.orca:
            return
                ((store.pluginRegistry.builtin(id: id) as? OrcaSessionPlugin)?.defaultDirectory
                ?? OrcaSessionPlugin.defaultRoot()).path
        case BuiltinPluginID.alma: return store.almaBridgeDirectory.path
        default: return store.dataDirectory.path
        }
    }

    func pluginDirectoryPath(id: String) -> String {
        Self.resolvePluginDirectory(id: id, in: store)
    }

    func setPluginDirectory(id: String, path: String?) {
        let expanded = path.map {
            ($0.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        }
        if let expanded,
            !expanded.hasPrefix("/")
                || expanded.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        {
            notice = "请选择绝对目录路径。"
            return
        }
        updateSessionSources {
            _ = try self.store.updatePluginOption(
                id: id, key: "home", value: expanded.map(JSONValue.string))
        }
    }

    func choosePluginDirectory(id: String, title: String) {
        let panel = NSOpenPanel()
        panel.title = "选择 \(title) 数据目录"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: pluginDirectoryPath(id: id), isDirectory: true)
        if panel.runModal() == .OK, let url = panel.url {
            setPluginDirectory(id: id, path: url.path)
        }
    }

    func saveRemoteTarget(
        id: String?, name: String, host: String, root: String, botmuxRoot: String? = nil,
        botmuxEnabled: Bool? = nil
    ) {
        let target = RemoteTarget(
            id: id ?? UUID().uuidString, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            host: host.trimmingCharacters(in: .whitespacesAndNewlines),
            sessionRoot: root.trimmingCharacters(in: .whitespacesAndNewlines),
            botmuxRoot: botmuxRoot?.trimmingCharacters(in: .whitespacesAndNewlines),
            botmuxEnabled: botmuxEnabled)
        updateSessionSources { try CodexRemoteSessionPlugin.saveTarget(target, in: self.store) }
    }

    func removeRemoteTarget(id: String) {
        updateSessionSources { try CodexRemoteSessionPlugin.removeTarget(id: id, in: self.store) }
    }

    private func updateSessionSources(_ operation: @escaping () throws -> Void) {
        guard !savingSourceConfiguration else { return }
        savingSourceConfiguration = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try operation()
                let report = try self.store.pluginDump()
                let targets = CodexRemoteSessionPlugin.targets(in: self.store)
                let snapshot = try self.store.refresh()
                DispatchQueue.main.async {
                    self.pluginDump = report
                    self.remoteTargets = targets
                    self.taskHook.updateSources(self.taskHookSources)
                    self.updateSourceWatchers()
                    self.snapshot = snapshot
                    self.notice = nil
                    self.savingSourceConfiguration = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.remoteTargets = CodexRemoteSessionPlugin.targets(in: self.store)
                    self.taskHook.updateSources(self.taskHookSources)
                    self.updateSourceWatchers()
                    self.notice = "来源设置保存或刷新失败：\(error.localizedDescription)"
                    self.savingSourceConfiguration = false
                }
            }
        }
    }

    func showSessions() {
        endRecording()
        page = .sessions
    }

    func popoverClosed() { endRecording() }

    func updateShortcut(_ action: ShortcutAction, binding: ShortcutBinding?) {
        var proposed = shortcuts
        proposed[action] = binding
        if applyShortcuts(proposed) { endRecording() }
    }

    func restoreDefaultShortcuts() {
        if applyShortcuts(ShortcutBinding.defaults) { endRecording() }
    }

    @discardableResult
    private func applyShortcuts(_ proposed: [ShortcutAction: ShortcutBinding]) -> Bool {
        do {
            try ShortcutBinding.validate(proposed)
            let data = try JSONEncoder().encode(proposed)
            try onShortcutConfiguration?(proposed)
            preferences.set(data, forKey: "sessionShortcuts")
            preferences.set(Self.shortcutSchemaVersion, forKey: "shortcutSchemaVersion")
            shortcuts = proposed
            shortcutMigrationWarning = nil
            shortcutStatus = proposed.isEmpty ? "全局快捷键已关闭" : "已保存 \(proposed.count) 项全局快捷键"
            return true
        } catch {
            shortcutStatus = error.localizedDescription
            return false
        }
    }

    func reportShortcutStatus(_ value: String) { shortcutStatus = value }

    func beginRecording(_ action: ShortcutAction) {
        if recordingAction == action {
            endRecording()
            return
        }
        let wasRecording = recordingAction != nil
        recordingAction = action
        if !wasRecording { onRecordingChanged?(true) }
    }

    func endRecording() {
        guard recordingAction != nil else { return }
        recordingAction = nil
        onRecordingChanged?(false)
    }

    deinit {
        timer?.invalidate()
        usageTimer?.invalidate()
        almaWatcher = nil
        orcaWatcher?.stop()
    }

    private func updateSourceWatchers() {
        guard servicesEnabled else { return }
        if !store.isPluginEnabled(id: BuiltinPluginID.alma) {
            almaWatcher = nil
        } else if almaWatcher == nil {
            almaWatcher = AlmaActivityWatcher(directory: store.almaBridgeDirectory, queue: queue) {
                [weak self] in
                guard let self else { return }
                do {
                    let result = try self.store.refreshPlugin(id: BuiltinPluginID.alma, fallbackToFull: false)
                    DispatchQueue.main.async { self.snapshot = result }
                } catch {
                    DispatchQueue.main.async { self.notice = error.localizedDescription }
                }
            }
        }
        if store.isPluginEnabled(id: BuiltinPluginID.orca) {
            let root = URL(fileURLWithPath: pluginDirectoryPath(id: BuiltinPluginID.orca), isDirectory: true)
            orcaWatcher?.update(root: root)
        } else {
            orcaWatcher?.update(root: nil)
        }
    }

    func refreshUsage() {
        guard servicesEnabled else { return }
        guard !isTestEnvironment else {
            notice = "测试模式使用合成数据，账户额度读取未启用。"
            return
        }
        guard !usageRefreshing else { return }
        usageRefreshing = true
        usageQueue.async { [weak self] in
            guard let self else { return }
            let updatedUsage: UsageSummary
            do {
                updatedUsage = try self.store.refreshUsage()
            } catch {
                updatedUsage = self.store.cachedUsage()
                DispatchQueue.main.async { self.notice = error.localizedDescription }
            }
            DispatchQueue.main.async {
                // Account refreshes must not replace newer session ordering from the scan queue
                // or block on session-scan locks.
                self.snapshot.usage = updatedUsage
                self.usageRefreshing = false
            }
        }
    }

    func refresh() {
        guard servicesEnabled else { return }
        guard !refreshing else { return }
        refreshing = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let result = try self.store.refresh()
                DispatchQueue.main.async {
                    self.snapshot = result
                    self.refreshing = false
                    self.drainPendingRefreshes()
                }
            } catch {
                DispatchQueue.main.async {
                    self.notice = error.localizedDescription
                    self.refreshing = false
                    self.drainPendingRefreshes()
                }
            }
        }
    }

    func refreshImmediately() {
        guard servicesEnabled else { return }
        guard !refreshing else {
            pendingFullRefresh = true
            return
        }
        refresh()
    }

    func refreshOrca() {
        guard servicesEnabled, store.isPluginEnabled(id: BuiltinPluginID.orca) else { return }
        guard !refreshing else {
            pendingOrcaRefresh = true
            return
        }
        refreshing = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let result = try self.store.refreshPlugin(id: BuiltinPluginID.orca, fallbackToFull: true)
                DispatchQueue.main.async {
                    self.snapshot = result
                    self.refreshing = false
                    self.drainPendingRefreshes()
                }
            } catch {
                DispatchQueue.main.async {
                    self.refreshing = false
                    self.drainPendingRefreshes()
                }
            }
        }
    }

    private func drainPendingRefreshes() {
        if pendingFullRefresh {
            pendingFullRefresh = false
            pendingOrcaRefresh = false
            refresh()
        } else if pendingOrcaRefresh {
            pendingOrcaRefresh = false
            refreshOrca()
        }
    }

    func toggleFavorite(_ session: SessionRecord) {
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try self.store.setFavorite(id: session.id, value: !session.isFavorite)
                let result = try self.store.snapshot()
                DispatchQueue.main.async { self.snapshot = result }
            } catch {
                DispatchQueue.main.async { self.notice = error.localizedDescription }
            }
        }
    }

    func openSession(_ session: SessionRecord) {
        enqueueOpen(.direct(session.id))
    }

    func navigate(_ action: SessionNavigationAction) {
        if action == .first && servicesEnabled {
            refreshBeforeFirstNavigation()
            return
        }
        enqueueOpen(.shortcut(action))
    }

    /// Ensures ⌘⇧\ ("first session") resolves against freshly scanned local timestamps rather than a stale
    /// periodic snapshot, with a tight timeout so keyboard navigation always stays snappy.
    private func refreshBeforeFirstNavigation() {
        guard !resolvingFreshFirst else { return }
        resolvingFreshFirst = true
        let finishLock = NSLock()
        var completed = false
        let finish: (IndexSnapshot?) -> Void = { [weak self] fresh in
            finishLock.lock()
            let alreadyCompleted = completed
            completed = true
            finishLock.unlock()
            DispatchQueue.main.async {
                guard let self else { return }
                if let fresh { self.snapshot = fresh }
                guard !alreadyCompleted else { return }
                self.resolvingFreshFirst = false
                self.enqueueOpen(.shortcut(.first))
            }
        }
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.4) {
            finish(nil)
        }
        queue.async { [weak self] in
            guard let self else {
                finish(nil)
                return
            }
            let fresh = try? self.store.refresh()
            finish(fresh)
        }
    }

    func performShortcut(_ action: ShortcutAction) {
        if let navigation = action.navigationAction {
            navigate(navigation)
        } else if action == .showPopover {
            onPopoverToggleRequested?()
        } else if action == .completeCurrent {
            completeCurrentSession()
        } else if action == .undoCompletion {
            enqueueOpen(.undoCompletion)
        }
    }

    private func undoLastCompletion() {
        while let id = completionHistory.last {
            guard let session = snapshot.sessions.first(where: { $0.id == id }), session.isCompleted else {
                completionHistory.removeLast()
                continue
            }
            applyCompletion(session, request: .undo)
            return
        }
        notice = "没有可撤回的完成记录。"
        if let session = snapshot.sessions.first(where: { $0.id == navigation.currentID }) {
            toast = SessionToast(session: session, message: "没有可撤回的完成记录", kind: .warning)
        }
    }

    private func completeCurrentSession() {
        guard !openingSession, openRequests.isEmpty else {
            notice = "正在切换会话，请稍后标记完成。"
            return
        }
        guard let window = completionWindow, uptime() < window.deadline,
            navigation.currentID == window.sessionID,
            let session = snapshot.sessions.first(where: { $0.id == window.sessionID }), !session.isCompleted
        else {
            notice = "请先通过换台打开会话，并在切换成功后 15 秒内标记完成。"
            if let session = snapshot.sessions.first(where: { $0.id == navigation.currentID }) {
                toast = SessionToast(session: session, message: "请先成功切换会话，再在 15 秒内标记完成", kind: .warning)
            }
            return
        }
        applyCompletion(session, request: .shortcut)
    }

    /// Mouse and context-menu actions only save status; automatic navigation is shortcut-only.
    func setCompleted(_ session: SessionRecord, value: Bool) {
        applyCompletion(session, request: .manual(value))
    }

    private func applyCompletion(_ session: SessionRecord, request: CompletionRequest) {
        guard !openingSession else {
            notice = "正在切换会话，请稍后更新状态。"
            return
        }
        let value = request.value
        let advanceToNext = request.advancesToNext
        let previousWindow = completionWindow
        let ordered = advanceToNext ? navigableSessions.map(\.id) : []
        let index = ordered.firstIndex(of: session.id)
        let successors = index.map { Array(ordered.dropFirst($0 + 1)) + Array(ordered.prefix($0)) } ?? []
        if advanceToNext || request.isUndo || (value && previousWindow?.sessionID == session.id) {
            completionWindow = nil
        }
        openingSession = true
        queue.async { [weak self] in
            guard let self else { return }
            do {
                let before = try self.store.snapshot()
                let wasCompleted = before.sessions.first(where: { $0.id == session.id })?.isCompleted == true
                if request.isUndo, !wasCompleted {
                    DispatchQueue.main.async {
                        self.snapshot = before
                        self.completionHistory.removeAll { $0 == session.id }
                        self.openingSession = false
                        self.completionWindow = previousWindow
                        self.undoLastCompletion()
                        self.processOpenRequests()
                    }
                    return
                }
                try self.store.setCompleted(id: session.id, value: value)
                let result = try self.store.snapshot()
                DispatchQueue.main.async {
                    self.snapshot = result
                    self.openingSession = false
                    self.notice = nil
                    if value, !wasCompleted {
                        self.completionHistory.removeAll { $0 == session.id }
                        self.completionHistory.append(session.id)
                        if self.completionHistory.count > 256 { self.completionHistory.removeFirst() }
                    } else if !value {
                        self.completionHistory.removeAll { $0 == session.id }
                    }
                    let remaining = advanceToNext ? self.navigableSessions : []
                    let remainingIDs = Set(remaining.map(\.id))
                    let next = successors.first(where: { remainingIDs.contains($0) }) ?? remaining.first?.id
                    if request.isUndo {
                        self.openRequests.insert(.afterUndoCompletion(session.id), at: 0)
                    } else if value, advanceToNext, let next {
                        self.openRequests.insert(.afterCompletion(next), at: 0)
                    } else {
                        var updated = session
                        updated.isCompleted = value
                        self.toast = SessionToast(
                            session: updated,
                            message: value
                                ? (advanceToNext
                                    ? "已完成 · 当前筛选中没有下一条未完成会话" + self.undoCompletionHint : "已标为完成")
                                : "已恢复为未完成", kind: .completed)
                    }
                    self.processOpenRequests()
                }
            } catch {
                DispatchQueue.main.async {
                    self.openingSession = false
                    self.completionWindow = previousWindow
                    self.notice = "状态保存失败：\(error.localizedDescription)"
                    self.toast = SessionToast(session: session, message: "状态保存失败 · 未切换会话", kind: .warning)
                    self.openRequests.removeAll()
                }
            }
        }
    }

    private func enqueueOpen(_ request: OpenRequest) {
        guard openRequests.count < 16 else { return }
        openRequests.append(request)
        processOpenRequests()
    }

    private var undoCompletionHint: String {
        shortcuts[.undoCompletion].map { " · \($0.display) 撤回并返回" } ?? ""
    }

    private func discardPendingOpens() {
        // A failed source open must still allow an already queued completion undo to run.
        openRequests.removeAll { request in
            if case .undoCompletion = request { return false }
            return true
        }
        processOpenRequests()
    }

    private func processOpenRequests() {
        guard !openingSession else { return }
        while !openRequests.isEmpty {
            let request = openRequests.removeFirst()
            let target: String?
            let action: SessionNavigationAction?
            let completedPrevious: Bool
            let undoneCompletion: Bool
            switch request {
            case .direct(let id):
                target = id
                action = nil
                completedPrevious = false
                undoneCompletion = false
            case .afterCompletion(let id):
                target = id
                action = nil
                completedPrevious = true
                undoneCompletion = false
            case .undoCompletion:
                undoLastCompletion()
                if openingSession { return }
                continue
            case .afterUndoCompletion(let id):
                target = id
                action = nil
                completedPrevious = false
                undoneCompletion = true
            case .shortcut(let value):
                action = value
                completedPrevious = false
                undoneCompletion = false
                target = navigation.target(
                    for: value, orderedIDs: navigableSessions.map(\.id),
                    availableIDs: Set(snapshot.sessions.filter { !$0.isCompleted }.map(\.id)))
            }
            guard let target, let session = snapshot.sessions.first(where: { $0.id == target }) else {
                continue
            }
            completionWindow = nil
            let failurePrefix =
                undoneCompletion ? "已撤回完成 · 会话未能打开：" : completedPrevious ? "上一项已完成 · 下一项未能打开：" : "未能打开："
            guard let value = session.openURL,
                let validated = store.validatedOpenURL(value), let url = URL(string: validated)
            else {
                navigation.didFailToOpen(session.id, action: action)
                let reason = session.openUnavailableReason ?? "尚无有效的来源链接，可在会话右键菜单中设置来源链接。"
                notice = reason
                toast = SessionToast(
                    session: session, message: failurePrefix + reason,
                    kind: .warning)
                discardPendingOpens()
                return
            }
            let scheme = url.scheme?.lowercased()
            let isDeepSeekHarness = scheme == "dsh"
            let isOrca = scheme == "orca"
            let applicationOnly = (isDeepSeekHarness || isOrca) && url.query == nil
            let appOnlyName = isOrca ? "Orca" : "DeepSeek Harness"
            openingSession = true
            openSource(url) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.openingSession = false
                    if let error {
                        self.navigation.didFailToOpen(session.id, action: action)
                        self.notice = error.localizedDescription
                        self.toast = SessionToast(
                            session: session,
                            message: (undoneCompletion
                                ? "已撤回完成 · 会话打开失败：" : completedPrevious ? "上一项已完成 · 下一项打开失败：" : "会话打开失败：")
                                + error.localizedDescription, kind: .warning)
                        self.discardPendingOpens()
                    } else {
                        self.navigation.didOpen(session.id, action: action)
                        let current = self.snapshot.sessions.first(where: { $0.id == session.id }) ?? session
                        if !current.isCompleted {
                            self.completionWindow = CompletionWindow(
                                sessionID: session.id, deadline: self.uptime() + 15)
                        }
                        if action != nil || completedPrevious || undoneCompletion || isDeepSeekHarness
                            || isOrca
                        {
                            let filtered = self.navigableSessions
                            let ordered =
                                filtered.contains(where: { $0.id == session.id })
                                ? filtered : self.snapshot.filteredSessions()
                            self.toast = SessionToast(
                                session: current,
                                position: ordered.firstIndex(where: { $0.id == session.id }).map { $0 + 1 },
                                total: ordered.count,
                                message: applicationOnly
                                    ? (undoneCompletion
                                        ? "已撤回完成 · 已打开 \(appOnlyName)"
                                        : completedPrevious
                                            ? "上一项已完成 · 已打开 \(appOnlyName)" + self.undoCompletionHint
                                            : "已打开 \(appOnlyName)")
                                    : undoneCompletion
                                        ? "已撤回完成 · 已返回会话"
                                        : completedPrevious ? "上一项已完成" + self.undoCompletionHint : "已切换会话",
                                completionShortcut: self.shortcuts[.completeCurrent]?.display,
                                completionDeadline: self.completionWindow?.deadline)
                        }
                        self.notice = nil
                        self.processOpenRequests()
                    }
                }
            }
            return
        }
    }

    func configureLink(_ session: SessionRecord) {
        let alert = NSAlert()
        alert.messageText = "设置来源链接"
        alert.informativeText =
            "粘贴 Codex 会话、飞书聊天/话题、DeepSeek Harness、Alma 或 Orca 会话链接以覆盖自动关联。dsh://open 或 orca://open 只打开应用。"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 430, height: 24))
        field.stringValue = session.openURL ?? ""
        field.placeholderString = "已核验的来源链接"
        alert.accessoryView = field
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")
        NSApplication.shared.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.async { [weak self] in
            guard let self else { return }
            do {
                try self.store.setOpenMapping(id: session.id, url: value)
                let result = try self.store.snapshot()
                DispatchQueue.main.async { self.snapshot = result }
            } catch {
                DispatchQueue.main.async { self.notice = error.localizedDescription }
            }
        }
    }

    func openWeb() {
        guard webReady else {
            notice = "本地 Web 尚未就绪。"
            return
        }
        NSWorkspace.shared.open(URL(string: "http://127.0.0.1:18784/")!)
    }

    // Explicit review mode only: render this app's own content view into a local artifact.
    // No desktop capture, permission changes or other applications are involved.
    func saveReviewScreenshot() {
        guard CommandLine.arguments.contains("--review"),
            let view = NSApplication.shared.windows.first(where: {
                $0.title == "换台 · 原生界面审阅"
            })?.contentView
        else { return }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            notice = "无法生成当前界面的截图。"
            return
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return }
        let target = store.dataDirectory.appendingPathComponent("native-review.png")
        do {
            try png.write(to: target, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            notice = "界面截图已保存至换台本地状态目录。"
        } catch { notice = "截图保存失败。" }
    }
}

private struct CompletionWindow {
    let sessionID: String
    let deadline: TimeInterval
}
