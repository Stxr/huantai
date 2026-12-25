import HuantaiCore
import SwiftUI

struct PluginSettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var specifierInput = ""
    @State private var editingOptionsPluginID: String?
    @State private var optionsDraft = ""

    private var builtinPlugins: [PluginDumpItem] {
        model.pluginDump.plugins.filter { $0.origin == .builtin }
    }

    private var externalPlugins: [PluginDumpItem] {
        model.pluginDump.plugins.filter { $0.origin == .external }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("插件管理").font(.system(size: 15, weight: .semibold))
                Text("核心保留会话与额度框架，内置与外部 JS/TS 插件（如私有 Token Plan）统一开关和配置。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // External JS/TS Plugins Card
            card {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("外部 JS/TS 插件", systemImage: "puzzlepiece.extension")
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text(model.pluginDump.runtime != nil ? "运行时就绪" : "未检测到 bun/node")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(model.pluginDump.runtime != nil ? Color.green : Color.orange)
                            .help(model.pluginDump.runtime ?? "安装 bun 或 node（>=22.6）以运行外部 JS/TS 插件")
                    }

                    if externalPlugins.isEmpty {
                        Text("暂无外部插件。可添加本地 .ts / .js / 目录，或输入 github:owner/repo、npm:包名安装私有 Token Plan 或会话插件。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        VStack(spacing: 0) {
                            ForEach(externalPlugins) { item in
                                externalPluginRow(item)
                                if item.id != externalPlugins.last?.id {
                                    Divider().padding(.vertical, 8)
                                }
                            }
                        }
                    }

                    Divider()

                    HStack(spacing: 8) {
                        TextField("本地路径 / github:owner/repo / npm:包名", text: $specifierInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                        Button("安装") {
                            let spec = specifierInput
                            specifierInput = ""
                            model.installExternalPlugin(specifier: spec)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(
                            model.pluginBusy
                                || specifierInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    HStack(spacing: 8) {
                        Button {
                            model.chooseAndInstallExternalPlugin()
                        } label: {
                            Label("选择本地文件/目录…", systemImage: "folder.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.pluginBusy)

                        Button {
                            model.openPluginsFolder()
                        } label: {
                            Label("打开插件目录", systemImage: "folder")
                        }
                        .buttonStyle(.bordered)

                        Spacer(minLength: 0)
                    }
                }
            }

            // Built-in Plugins Card (Magpie-style preset + toggle list)
            card(padding: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("默认内置插件").font(.system(size: 12, weight: .medium))
                            Text("预设决定默认启用的模块，可单独开关。").font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 4) {
                            ForEach(PluginPreset.allCases, id: \.self) { preset in
                                let active = model.pluginDump.preset == preset
                                Button(preset == .essentials ? "精简" : "全部") {
                                    model.setPluginPreset(preset)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? .primary : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    active ? Color.accentColor.opacity(0.18) : Color.clear,
                                    in: Capsule()
                                )
                                .disabled(model.pluginBusy)
                            }
                        }
                        .padding(2)
                        .background(.quaternary, in: Capsule())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    Divider().padding(.horizontal, 14)

                    DisclosureGroup(
                        "展开内置插件列表（\(builtinPlugins.filter(\.enabled).count)/\(builtinPlugins.count) 已启用）"
                    ) {
                        VStack(spacing: 0) {
                            ForEach(builtinPlugins) { item in
                                builtinPluginRow(item)
                                if item.id != builtinPlugins.last?.id {
                                    Divider().padding(.horizontal, 4)
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
        .controlSize(.small)
        .onAppear { model.reloadPluginDump() }
    }

    private func externalPluginRow(_ item: PluginDumpItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.name).font(.system(size: 12, weight: .semibold))
                        Text("v\(item.version)").font(.system(size: 10)).foregroundStyle(.secondary)
                        ForEach(item.capabilities, id: \.self) { cap in
                            Text(cap.title)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    Text(item.id + (item.source.map { " · \($0)" } ?? ""))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Toggle(
                    "",
                    isOn: Binding(
                        get: { item.enabled },
                        set: { model.setPluginEnabled(id: item.id, enabled: $0) }
                    )
                )
                .labelsHidden()
                .disabled(model.pluginBusy)
            }

            HStack(spacing: 8) {
                Button("试运行") { model.testPlugin(id: item.id) }
                    .buttonStyle(.bordered)
                    .disabled(model.pluginBusy)
                Button(editingOptionsPluginID == item.id ? "收起配置" : "配置项") {
                    if editingOptionsPluginID == item.id {
                        editingOptionsPluginID = nil
                    } else {
                        editingOptionsPluginID = item.id
                        if let data = try? HuantaiJSON.encoder().encode(item.options),
                            let text = String(data: data, encoding: .utf8)
                        {
                            optionsDraft = text
                        } else {
                            optionsDraft = "{}"
                        }
                    }
                }
                .buttonStyle(.bordered)
                Spacer()
                Button("移除", role: .destructive) { model.removeExternalPlugin(id: item.id) }
                    .buttonStyle(.bordered)
                    .disabled(model.pluginBusy)
            }

            if editingOptionsPluginID == item.id {
                VStack(alignment: .leading, spacing: 6) {
                    Text("JSON 配置项（传递给 ctx.options）：")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    TextEditor(text: $optionsDraft)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(height: 76)
                        .padding(4)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    HStack {
                        Button("保存配置") {
                            model.setPluginOptions(id: item.id, jsonText: optionsDraft)
                            editingOptionsPluginID = nil
                        }
                        .buttonStyle(.borderedProminent)
                        Button("取消") { editingOptionsPluginID = nil }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func builtinPluginRow(_ item: PluginDumpItem) -> some View {
        let caps = item.capabilities.map(\.title).joined(separator: " / ")
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name).font(.system(size: 11, weight: .medium))
                    Text(item.id).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(.tertiary)
                }
                Text("\(caps) · 来源：\(item.enabledSource)")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Toggle(
                "",
                isOn: Binding(
                    get: { item.enabled },
                    set: { model.setPluginEnabled(id: item.id, enabled: $0) }
                )
            )
            .labelsHidden()
            .disabled(model.pluginBusy)
        }
        .padding(.vertical, 6)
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
}
