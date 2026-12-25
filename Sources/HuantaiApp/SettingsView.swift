import AppKit
import HuantaiBuiltinPlugins
import HuantaiCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    // Native previews use the same content without AppKit's non-renderable scroll view.
    var scrollContent = true

    var body: some View {
        VStack(spacing: 0) {
            header
            if scrollContent {
                ScrollView { content }
                    .frame(minHeight: 0, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    content.frame(width: geometry.size.width, alignment: .top)
                }.clipped()
            }
            footer
        }
        .onDisappear { model.endRecording() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 28) {
            shortcuts
            general
            PluginSettingsView(model: model)
            CLISettingsView()
            if model.isExtensionPluginEnabled(BuiltinPluginID.taskHooks) {
                taskHooks
            }
            connections
            if model.isExtensionPluginEnabled(BuiltinPluginID.feishuBot) {
                FeishuBotSettingsView(manager: model.feishuBot)
            }
            syncStatus
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 20)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button {
                model.showSessions()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 32, height: 32)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .help("返回会话（Esc）")
            .accessibilityLabel("返回会话列表")
            VStack(alignment: .leading, spacing: 3) {
                Text("设置").font(.system(size: 19, weight: .semibold))
                Text("把换台调整成你的习惯").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 18)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeading("通用与外观", subtitle: "登录启动、主题和菜单栏显示。")
            card(padding: 0) { LoginItemSettingView(manager: model.loginItem) }
            card {
                HStack(spacing: 10) {
                    themeOption("system", title: "跟随系统", symbol: "desktopcomputer")
                    themeOption("light", title: "浅色", symbol: "sun.max")
                    themeOption("dark", title: "深色", symbol: "moon")
                }
            }
            card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("菜单栏图标").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)
                    ForEach(MenuBarIconMode.allCases) { mode in
                        menuBarIconOption(mode)
                        if mode != MenuBarIconMode.allCases.last {
                            Divider().padding(.horizontal, 14)
                        }
                    }
                }
            }
            if model.menuBarIconMode != .logo {
                let quotaOptions = model.availableMenuBarQuotaOptions
                card(padding: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("菜单栏额度来源").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 4)
                        ForEach(Array(quotaOptions.enumerated()), id: \.element.selection) { index, option in
                            menuBarQuotaOptionRow(option)
                            if index != quotaOptions.count - 1 {
                                Divider().padding(.horizontal, 14)
                            }
                        }
                    }
                }
            }
        }
    }

    private var taskHooks: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeading("任务音效", subtitle: "任务开始、完成或失败时，播放你选的声音。")
            TaskHookSettingView(manager: model.taskHook, sources: model.taskHookSources)
        }
    }

    private func menuBarIconOption(_ mode: MenuBarIconMode) -> some View {
        let selected = model.menuBarIconMode == mode
        return Button {
            model.setMenuBarIconMode(mode)
        } label: {
            SettingsOptionRow(
                symbol: mode == .logo ? "rectangle.on.rectangle" : "circle.dashed.inset.filled",
                title: mode.title, subtitle: mode.subtitle, selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("菜单栏图标：\(mode.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func menuBarQuotaOptionRow(
        _ option: (selection: QuotaTrackSelection, title: String, subtitle: String, symbol: String)
    ) -> some View {
        let selected = model.menuBarQuotaSelection == option.selection
        return Button {
            model.setMenuBarQuotaSelection(option.selection)
        } label: {
            SettingsOptionRow(
                symbol: option.symbol,
                title: option.title, subtitle: option.subtitle, selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("菜单栏额度来源：\(option.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func themeOption(_ value: String, title: String, symbol: String) -> some View {
        let selected = model.appearance == value
        let previewDark = value == "dark" || (value == "system" && colorScheme == .dark)
        return Button {
            model.setAppearance(value)
        } label: {
            VStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 3) {
                        Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(previewDark ? .white.opacity(0.45) : .black.opacity(0.25))
                            .frame(width: 19, height: 3)
                        Spacer(minLength: 0)
                    }
                    Capsule().fill(Color.green.opacity(0.9)).frame(height: 3)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(previewDark ? .white.opacity(0.18) : .black.opacity(0.1)).frame(height: 9)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(previewDark ? .white.opacity(0.18) : .black.opacity(0.1)).frame(height: 9)
                }
                .padding(9)
                .background(previewDark ? Color(white: 0.16) : .white, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.15)))
                HStack(spacing: 4) {
                    Image(systemName: symbol)
                    Text(title)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            }
            .padding(9)
            .frame(maxWidth: .infinity)
            .background(
                selected ? Color.accentColor.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 11)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)主题")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeading("快捷键", subtitle: "点击右侧键位修改，在其他应用中也能使用。")
            card(padding: 0) {
                VStack(spacing: 0) {
                    shortcutGroup("打开换台", actions: [.showPopover])
                    Divider().padding(.horizontal, 14)
                    shortcutGroup("切换会话", actions: ShortcutAction.navigationActions)
                    Divider().padding(.horizontal, 14)
                    shortcutGroup("完成与撤回", actions: [.completeCurrent, .undoCompletion])
                }
            }
            if let warning = model.shortcutMigrationWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: model.recordingAction == nil ? "info.circle" : "keyboard")
                Text(
                    model.recordingAction == nil
                        ? model.shortcutStatus : "按下新的组合键，Esc 取消。\n\(model.shortcutStatus)"
                )
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11))
            .foregroundStyle(model.recordingAction == nil ? Color.secondary : .accentColor)
            HStack {
                Button("恢复默认") { model.restoreDefaultShortcuts() }.buttonStyle(.bordered)
                Spacer()
                if model.recordingAction != nil {
                    Button("取消录入") { model.endRecording() }.buttonStyle(.bordered)
                }
            }
            .controlSize(.small)
            DisclosureGroup("快捷键使用说明") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("浮窗开关：按一次打开，再按一次关闭，保留当前页面。")
                    Text("切换会话：沿用当前排序和筛选；后退、前进返回通过换台打开过的会话。")
                    Text("完成：成功打开会话后 15 秒内可用，完成后切换下一条。已完成任务可在列表筛选中查看。")
                    Text("撤回：恢复本次运行中最近完成的任务并返回该会话，可连续撤回，不受 15 秒限制。")
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func shortcutGroup(_ title: String, actions: [ShortcutAction]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 2)
            ForEach(actions, id: \.self) { action in
                shortcutRow(action)
            }
        }
    }

    private func shortcutRow(_ action: ShortcutAction) -> some View {
        let recording = model.recordingAction == action
        return HStack(spacing: 12) {
            Text(action.title).font(.system(size: 12, weight: .medium))
            Spacer(minLength: 12)
            HStack(spacing: 12) {
                Button {
                    model.beginRecording(action)
                } label: {
                    keycap(model.shortcuts[action], active: recording)
                }
                .buttonStyle(.plain)
                .help("点击录入快捷键；按 Esc 取消")
                .accessibilityLabel("设置\(action.title)快捷键")
                Button {
                    model.updateShortcut(action, binding: nil)
                } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary).frame(width: 28, height: 28)
                        .background(Color.secondary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).disabled(model.shortcuts[action] == nil)
                .help("取消此快捷键").accessibilityLabel("取消\(action.title)快捷键")
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var connections: some View {
        let localSourcePlugins = model.configurableLocalSourcePlugins
        return VStack(alignment: .leading, spacing: 16) {
            sectionHeading("会话来源", subtitle: "管理本机目录和远端 SSH 连接。")
            card(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(Array(localSourcePlugins.enumerated()), id: \.element.id) { index, item in
                        sessionSourceRow(item)
                        if index != localSourcePlugins.count - 1 { Divider().padding(.horizontal, 14) }
                    }
                }
            }
            Text("本机来源独立开关；目录修改后自动刷新。")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.isExtensionPluginEnabled(BuiltinPluginID.codexRemote) {
                card {
                    DisclosureGroup("远端 Codex") {
                        RemoteConnectionsView(model: model, showsHeading: false).padding(.top, 12)
                    }
                    .font(.system(size: 12, weight: .medium))
                }
            }
        }
        .controlSize(.small)
    }

    private var syncStatus: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionHeading("同步与状态", subtitle: "查看连接状态，手动更新会话和额度。")
            card(padding: 0) {
                VStack(spacing: 0) {
                    if model.snapshot.sources.isEmpty {
                        Label("正在读取来源状态…", systemImage: "externaldrive")
                            .font(.system(size: 12)).foregroundStyle(.secondary).padding(16)
                    } else {
                        ForEach(model.snapshot.sources, id: \.id) { source in
                            HStack(alignment: .top, spacing: 12) {
                                icon(
                                    source.id == "botmux"
                                        ? "bubble.left.and.bubble.right"
                                        : source.id == "orca" ? "macwindow" : "terminal",
                                    color: .accentColor)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(source.name).font(.system(size: 12, weight: .medium))
                                    Text(source.status).font(.system(size: 11)).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(14)
                            if source.id != model.snapshot.sources.last?.id {
                                Divider().padding(.horizontal, 14)
                            }
                        }
                    }
                }
            }
            card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("会话同步", systemImage: "arrow.triangle.2.circlepath")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("本机 5 秒 · 远端 30 秒").font(.system(size: 11, weight: .medium)).foregroundStyle(
                            Color.accentColor)
                    }
                    HStack {
                        Text("最新更新").foregroundStyle(.secondary)
                        Spacer()
                        Text(model.snapshot.updatedAt.formatted(.dateTime.hour().minute().second()))
                            .monospacedDigit()
                    }.font(.system(size: 11))
                    if let scan = model.snapshot.scan {
                        HStack {
                            Text("最近扫描耗时").foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.1f ms", scan.durationMilliseconds)).monospacedDigit()
                        }.font(.system(size: 11))
                    }
                    Button {
                        model.refresh()
                    } label: {
                        Label(model.refreshing ? "正在刷新…" : "刷新会话", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).disabled(model.refreshing)
                }
            }
            card {
                VStack(alignment: .leading, spacing: 10) {
                    Label("账户额度", systemImage: "chart.bar").font(.system(size: 12, weight: .medium))
                    VStack(alignment: .leading, spacing: 4) {
                        if model.snapshot.usage.providers.isEmpty {
                            Text("未连接任何额度插件").font(.system(size: 11)).foregroundStyle(.secondary)
                        } else {
                            ForEach(model.snapshot.usage.providers) { provider in
                                Text("\(provider.name)：\(provider.status)")
                                    .font(.system(size: 11)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Divider()
                    Toggle(
                        "显示余额今日安全线",
                        isOn: Binding(
                            get: { model.balanceLastDay != nil },
                            set: { model.setBalanceLastDay($0 ? Date() : nil) }
                        ))
                    if let day = model.balanceLastDay {
                        DatePicker(
                            "最后可用日",
                            selection: Binding(
                                get: { model.balanceLastDay ?? day },
                                set: { model.setBalanceLastDay($0) }),
                            displayedComponents: .date)
                        Text("按每天首次读取的余额均分，包含今天和最后可用日。安全线当天固定，次日重新计算。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                    Text("每 5 分钟自动更新").font(.system(size: 11)).foregroundStyle(.tertiary)
                    Button {
                        model.refreshUsage()
                    } label: {
                        Label("刷新账户额度", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                }
            }
            Button {
                model.openWeb()
            } label: {
                Label("打开 Web 详情", systemImage: "globe").frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).disabled(!model.webReady)
            if CommandLine.arguments.contains("--review") {
                Button("保存界面截图") { model.saveReviewScreenshot() }
            }
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .controlSize(.small)
    }

    private func sessionSourceRow(_ item: LocalSourcePluginInfo) -> some View {
        let path = model.pluginDirectoryPath(id: item.id)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let displayPath = path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                model.setPluginEnabled(id: item.id, enabled: !item.enabled)
            } label: {
                SettingsOptionRow(
                    symbol: item.symbol, title: item.name,
                    subtitle: item.id == BuiltinPluginID.alma
                        ? (item.enabled ? "已启用 · 内置 Hooks" : "开启后自动注册 Alma 内置 Hooks")
                        : (item.enabled ? "已启用 · 只读会话索引" : "已关闭"),
                    selected: item.enabled)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(item.name) 会话来源")
            .accessibilityAddTraits(item.enabled ? .isSelected : [])
            VStack(alignment: .leading, spacing: 8) {
                Text(displayPath).font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(path)
                if item.supportsDirectoryPicker {
                    HStack {
                        Button("选择目录…") { model.choosePluginDirectory(id: item.id, title: item.name) }
                            .accessibilityLabel("选择 \(item.name) 数据目录")
                        Button("恢复默认目录") { model.setPluginDirectory(id: item.id, path: nil) }
                            .accessibilityLabel("恢复 \(item.name) 默认目录")
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 14)
        }
        .disabled(model.savingSourceConfiguration || model.pluginBusy)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().padding(.horizontal, 20)
            HStack {
                Image(systemName: "rectangle.on.rectangle").foregroundStyle(Color.accentColor)
                Text("换台").foregroundStyle(.secondary)
                Spacer()
                Button("退出换台") { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .font(.system(size: 11)).padding(.horizontal, 20).padding(.vertical, 14)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sectionHeading(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card<Content: View>(padding: CGFloat = 14, @ViewBuilder content: () -> Content) -> some View
    {
        content().padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.045) : Color.white.opacity(0.6),
                in: RoundedRectangle(cornerRadius: 15)
            )
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.secondary.opacity(0.12)))
    }

    private func icon(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 15))
            .foregroundStyle(color).frame(width: 34, height: 34)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    private func keycap(_ binding: ShortcutBinding?, active: Bool = false) -> some View {
        let text: String
        if active {
            text = "按下组合键…"
        } else if let binding {
            let modifiers: [(NSEvent.ModifierFlags, String)] = [
                (.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘"),
            ]
            let symbols = modifiers.filter { binding.flags.contains($0.0) }.map { $0.1 }
            text = (symbols + [binding.keyLabel]).joined(separator: "\u{2009}")
        } else {
            text = "未设置"
        }
        return Text(text).font(.system(size: 13, weight: .medium, design: .monospaced))
            .foregroundStyle(active ? Color.accentColor : .primary)
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 12).frame(width: 132, height: 36)
            .background(
                active ? Color.accentColor.opacity(0.1) : Color.secondary.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(active ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.18)))
    }
}

private struct LoginItemSettingView: View {
    @ObservedObject var manager: LoginItemManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                manager.setEnabled(!manager.isRegistered)
            } label: {
                SettingsOptionRow(
                    symbol: "power", title: "开机运行", subtitle: manager.statusDescription,
                    selected: manager.isRegistered,
                    subtitleColor: manager.status == .requiresApproval ? .orange : .secondary)
            }
            .buttonStyle(.plain)
            .help(manager.isRegistered ? "点击关闭开机运行" : "点击开启开机运行")
            .accessibilityLabel("开机运行")
            .accessibilityValue(manager.statusDescription)
            .accessibilityAddTraits(manager.isRegistered ? .isSelected : [])
            if manager.status == .requiresApproval || manager.errorMessage != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if manager.status == .requiresApproval {
                        Button("打开登录项设置") { manager.showSystemSettings() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                    if let error = manager.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11)).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
        }
        .onAppear { manager.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
            _ in manager.refresh()
        }
    }
}

struct SettingsOptionRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    let selected: Bool
    var subtitleColor = Color.secondary

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 16)).frame(width: 22)
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
                Text(subtitle).font(.system(size: 11)).foregroundStyle(subtitleColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}
