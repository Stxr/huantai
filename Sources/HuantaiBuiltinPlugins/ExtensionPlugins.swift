import Foundation
import HuantaiCore

/// Built-in optional extension plugins (modeled after Magpie's `builtin` feature plugins).
public enum BuiltinExtensionPlugins {
    public static let localWeb = BasicExtensionPlugin(
        manifest: PluginManifest(
            id: BuiltinPluginID.localWeb,
            name: "本机 Web 详情",
            version: "1.0.0",
            description: "在 127.0.0.1:18784 启动只读本机 Web 面板查看会话与额度详情",
            origin: .builtin,
            capabilities: [.extension],
            defaultEnabledInEssentials: false,
            defaultEnabledInAll: true,
            symbol: "globe"))

    public static let feishuBot = BasicExtensionPlugin(
        manifest: PluginManifest(
            id: BuiltinPluginID.feishuBot,
            name: "飞书看板机器人",
            version: "1.0.0",
            description: "在飞书私聊中通过 /status 查看额度、筛选并打开会话卡片",
            origin: .builtin,
            capabilities: [.extension],
            defaultEnabledInEssentials: false,
            defaultEnabledInAll: true,
            symbol: "paperplane"))

    public static let taskHooks = BasicExtensionPlugin(
        manifest: PluginManifest(
            id: BuiltinPluginID.taskHooks,
            name: "任务状态音效 Hook",
            version: "1.0.0",
            description: "在任务开始、完成或失败时播放提示音并即时刷新列表",
            origin: .builtin,
            capabilities: [.extension],
            defaultEnabledInEssentials: false,
            defaultEnabledInAll: true,
            symbol: "speaker.wave.2"))
}
