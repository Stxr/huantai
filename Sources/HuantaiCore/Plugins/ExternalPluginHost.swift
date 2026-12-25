import Darwin
import Foundation

public struct JSRuntimeInfo: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case bun
        case node
    }

    public var kind: Kind
    public var executable: URL

    public var displayName: String {
        "\(kind.rawValue) (\(executable.path))"
    }
}

/// Runs external JS/TS Huantai plugins inside a short-lived Bun or Node subprocess,
/// using a strict JSON stdin/stdout contract (inspired by Magpie's plugin host).
public struct ExternalPluginHost: Sendable {
    private let environment: [String: String]
    private static let maxResponseBytes = 4 * 1024 * 1024
    private static let hostScriptVersion = "1"

    public init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    /// Discovers Bun (preferred for native TS/ESM speed) or Node (v22.6+ supports TS stripping natively).
    public func detectRuntime() -> JSRuntimeInfo? {
        if let override = environment["HUANTAI_PLUGIN_RUNTIME"]?.trimmingCharacters(
            in: .whitespacesAndNewlines),
            !override.isEmpty
        {
            let url = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                let kind: JSRuntimeInfo.Kind =
                    url.lastPathComponent.lowercased().contains("bun") ? .bun : .node
                return JSRuntimeInfo(kind: kind, executable: url)
            }
        }
        let dirs = CLIEnvironment.searchDirectories(in: environment)
        for name in ["bun", "node"] {
            for dir in dirs {
                let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: candidate.path) {
                    return JSRuntimeInfo(
                        kind: name == "bun" ? .bun : .node,
                        executable: candidate)
                }
            }
        }
        return nil
    }

    /// Inspects a JS/TS plugin entry file and extracts its declared manifest and exported hook names.
    public func inspectManifest(
        entry: URL,
        dataDirectory: URL,
        timeout: TimeInterval = 12
    ) throws -> InspectedPluginManifest {
        let data = try invokeRaw(
            action: "manifest",
            entry: entry,
            pluginID: entry.deletingPathExtension().lastPathComponent,
            options: [:],
            payload: [:],
            dataDirectory: dataDirectory,
            timeout: timeout)
        let envelope = try decodeEnvelope(InspectedPluginManifest.self, from: data)
        return envelope
    }

    public func invoke<ResultType: Decodable>(
        action: String,
        entry: URL,
        pluginID: String,
        options: [String: JSONValue],
        payload: [String: JSONValue] = [:],
        dataDirectory: URL,
        timeout: TimeInterval = 15,
        as type: ResultType.Type = ResultType.self
    ) throws -> ResultType {
        let data = try invokeRaw(
            action: action,
            entry: entry,
            pluginID: pluginID,
            options: options,
            payload: payload,
            dataDirectory: dataDirectory,
            timeout: timeout)
        return try decodeEnvelope(ResultType.self, from: data)
    }

    private struct HostEnvelope<Payload: Decodable>: Decodable {
        var ok: Bool
        var result: Payload?
        var error: String?
    }

    private struct HostErrorEnvelope: Decodable {
        var ok: Bool?
        var error: String?
    }

    private func decodeEnvelope<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = HuantaiJSON.decoder()
        guard let envelope = try? decoder.decode(HostEnvelope<T>.self, from: data) else {
            if let err = try? JSONDecoder().decode(HostErrorEnvelope.self, from: data),
                let message = err.error, !message.isEmpty
            {
                throw PluginError.executionFailed(message)
            }
            throw PluginError.invalidResponse("插件未返回合法 JSON 协议响应。")
        }
        guard envelope.ok else {
            throw PluginError.executionFailed(envelope.error ?? "插件执行返回失败状态。")
        }
        guard let result = envelope.result else {
            throw PluginError.invalidResponse("插件返回结果为空。")
        }
        return result
    }

    private func invokeRaw(
        action: String,
        entry: URL,
        pluginID: String,
        options: [String: JSONValue],
        payload: [String: JSONValue],
        dataDirectory: URL,
        timeout: TimeInterval
    ) throws -> Data {
        guard timeout.isFinite, timeout > 0 else {
            throw PluginError.executionFailed("无效的插件超时设置。")
        }
        guard FileManager.default.fileExists(atPath: entry.path) else {
            throw PluginError.executionFailed("插件入口文件不存在：\(entry.path)")
        }
        guard let runtime = detectRuntime() else {
            throw PluginError.runtimeUnavailable("请安装 bun 或 node（推荐 Node >= 22.6 或 Bun）。")
        }
        let hostScript = try ensureHostScript(in: dataDirectory)

        struct HostRequest: Encodable {
            var action: String
            var entry: String
            var context: HostContext
            var payload: [String: JSONValue]
        }
        struct HostContext: Encodable {
            var pluginId: String
            var options: [String: JSONValue]
            var dataDir: String
            var now: String
        }

        let request = HostRequest(
            action: action,
            entry: entry.standardizedFileURL.path,
            context: HostContext(
                pluginId: pluginID,
                options: options,
                dataDir: dataDirectory.standardizedFileURL.path,
                now: ISO8601DateFormatter().string(from: Date())),
            payload: payload)
        let requestData = try HuantaiJSON.encoder().encode(request)

        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        let errorPipe = Pipe()
        _ = fcntl(inputPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        process.executableURL = runtime.executable
        process.environment = CLIEnvironment.forExecutable(runtime.executable, inheriting: environment)
        let ext = entry.pathExtension.lowercased()
        let isTypeScript = ext == "ts" || ext == "mts" || ext == "cts"
        switch runtime.kind {
        case .bun:
            process.arguments = [hostScript.path]
        case .node:
            var args = ["--no-warnings"]
            if isTypeScript {
                args.append("--experimental-strip-types")
            }
            args.append(hostScript.path)
            process.arguments = args
        }
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = errorPipe

        defer {
            try? inputPipe.fileHandleForWriting.close()
            if process.isRunning {
                process.terminate()
                let deadline = ProcessInfo.processInfo.systemUptime + 0.25
                while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                if process.isRunning {
                    Darwin.kill(process.processIdentifier, SIGKILL)
                }
            }
            try? outputPipe.fileHandleForReading.close()
            try? errorPipe.fileHandleForReading.close()
        }

        do {
            try process.run()
        } catch {
            throw PluginError.executionFailed("无法启动 \(runtime.kind.rawValue)：\(error.localizedDescription)")
        }

        do {
            try inputPipe.fileHandleForWriting.write(contentsOf: requestData)
            try inputPipe.fileHandleForWriting.close()
        } catch {
            throw PluginError.executionFailed("无法向插件宿主写入请求。")
        }

        let outputData = try readAll(
            descriptor: outputPipe.fileHandleForReading.fileDescriptor,
            deadline: ProcessInfo.processInfo.systemUptime + timeout)
        process.waitUntilExit()

        if !outputData.isEmpty {
            return outputData
        }
        let stderrData = (try? errorPipe.fileHandleForReading.read(upToCount: 8192)) ?? Data()
        let stderrText = String(decoding: stderrData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus != 0 {
            let detail =
                stderrText.isEmpty ? "退出码 \(process.terminationStatus)" : String(stderrText.prefix(400))
            throw PluginError.executionFailed(detail)
        }
        throw PluginError.invalidResponse("插件未输出任何结果。")
    }

    private func readAll(descriptor: Int32, deadline: TimeInterval) throws -> Data {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw PluginError.executionFailed("插件管道初始化失败。")
        }
        var buffer = Data()
        while ProcessInfo.processInfo.systemUptime < deadline {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { break }
            var pfd = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let ready = Darwin.poll(&pfd, 1, Int32(max(1, min(250, remaining * 1000))))
            if ready < 0 {
                if errno == EINTR { continue }
                throw PluginError.executionFailed("插件管道读取失败。")
            }
            if ready == 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let count = Darwin.read(descriptor, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk.prefix(count))
                guard buffer.count <= Self.maxResponseBytes else {
                    throw PluginError.responseTooLarge
                }
            } else if count == 0 {
                return buffer
            } else if errno != EAGAIN && errno != EINTR {
                throw PluginError.executionFailed("插件管道读取异常。")
            }
        }
        throw PluginError.timeout
    }

    private func ensureHostScript(in dataDirectory: URL) throws -> URL {
        let runtimeDir = dataDirectory.appendingPathComponent("runtime", isDirectory: true)
        try FileManager.default.createDirectory(
            at: runtimeDir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let scriptURL = runtimeDir.appendingPathComponent("plugin-host-v\(Self.hostScriptVersion).mjs")
        let expected = Data(Self.hostScriptSource.utf8)
        if let existing = try? Data(contentsOf: scriptURL), existing == expected {
            return scriptURL
        }
        try expected.write(to: scriptURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    /// Minimal, zero-dependency ESM plugin host supporting both Bun and Node (JS & TS).
    /// Redirects console.log to stderr so stray debug prints never corrupt JSON stdout.
    static let hostScriptSource = #"""
        import { pathToFileURL } from 'node:url';
        import fs from 'node:fs';

        const writeStdout = process.stdout.write.bind(process.stdout);
        console.log = (...args) => console.error(...args);
        console.info = (...args) => console.error(...args);
        console.debug = (...args) => console.error(...args);

        function emit(payload) {
          writeStdout(JSON.stringify(payload) + '\n');
        }

        function normalizeDate(value) {
          if (value == null) return null;
          if (value instanceof Date) {
            return Number.isFinite(value.getTime()) ? value.toISOString() : null;
          }
          if (typeof value === 'number' && Number.isFinite(value)) {
            const ms = value > 1e12 ? value : value * 1000;
            const d = new Date(ms);
            return Number.isFinite(d.getTime()) ? d.toISOString() : null;
          }
          if (typeof value === 'string' && value.trim()) {
            const stamp = Date.parse(value);
            if (Number.isFinite(stamp)) return new Date(stamp).toISOString();
          }
          return null;
        }

        function resolvePluginExports(mod) {
          let def = mod?.default;
          if (typeof def === 'function') {
            def = def();
          }
          const merged = (def && typeof def === 'object') ? { ...def, ...mod } : { ...mod };
          return merged;
        }

        function normalizeQuota(raw, ctx) {
          if (!raw || typeof raw !== 'object') {
            throw new Error('fetchQuota must return an object');
          }
          const rawTracks = Array.isArray(raw.tracks)
            ? raw.tracks
            : (raw.windows || raw.balance || raw.weekly)
              ? [{
                  id: raw.trackId || 'default',
                  name: raw.name || ctx.pluginId,
                  subtitle: raw.subtitle || null,
                  windows: raw.windows || (raw.weekly ? [{ id: 'weekly', label: '周额度', isPrimary: true, ...raw.weekly }] : []),
                  balance: raw.balance || null,
                  resetCount: raw.resetCount ?? null,
                  resetCredits: raw.resetCredits ?? null,
                }]
              : [];

          const tracks = rawTracks.map((t, idx) => {
            const windows = (Array.isArray(t.windows) ? t.windows : []).map((w, wIdx) => {
              let usedPercent = Number(w.usedPercent);
              if (!Number.isFinite(usedPercent) && Number.isFinite(Number(w.remainingPercent))) {
                usedPercent = 100 - Number(w.remainingPercent);
              } else if (!Number.isFinite(usedPercent) && Number.isFinite(Number(w.remainingFraction))) {
                usedPercent = (1 - Number(w.remainingFraction)) * 100;
              }
              const resetsAt = normalizeDate(w.resetsAt ?? w.resetTime ?? w.resetAt);
              const duration = Number(w.windowDurationMins ?? w.durationMins ?? (w.id === '5h' ? 300 : w.id === 'daily' ? 1440 : 10080));
              if (!Number.isFinite(usedPercent) || !resetsAt || !Number.isFinite(duration) || duration <= 0) {
                return null;
              }
              return {
                id: String(w.id || `window-${wIdx}`),
                label: String(w.label || w.id || `窗口 ${wIdx + 1}`),
                usedPercent: Math.min(100, Math.max(0, usedPercent)),
                windowDurationMins: Math.round(duration),
                resetsAt,
                isPrimary: Boolean(w.isPrimary),
              };
            }).filter(Boolean);

            let balance = null;
            if (t.balance && typeof t.balance === 'object') {
              const unlimited = Boolean(t.balance.unlimited);
              const amount = unlimited ? null : Number(t.balance.amount ?? t.balance.balance);
              balance = {
                label: String(t.balance.label || '余额'),
                amount: (!unlimited && Number.isFinite(amount) && amount >= 0) ? amount : null,
                unit: t.balance.unit != null ? String(t.balance.unit) : null,
                unlimited,
                supportsDailyReserve: Boolean(t.balance.supportsDailyReserve),
              };
            }

            const resetCredits = Array.isArray(t.resetCredits)
              ? t.resetCredits.slice(0, 128).map(c => ({
                  expiresAt: normalizeDate(c?.expiresAt),
                  expirationKnown: c?.expirationKnown !== false,
                }))
              : null;

            return {
              id: String(t.id || (idx === 0 ? 'default' : `track-${idx}`)),
              name: String(t.name || t.id || ctx.pluginId),
              subtitle: t.subtitle != null ? String(t.subtitle) : null,
              windows,
              balance,
              resetCount: Number.isInteger(t.resetCount) && t.resetCount >= 0 ? t.resetCount : null,
              resetCredits,
            };
          });

          return {
            pluginID: ctx.pluginId,
            name: String(raw.name || ctx.pluginId),
            tracks,
            observedAt: normalizeDate(raw.observedAt) || new Date().toISOString(),
            status: String(raw.status || '插件实时读取'),
            source: String(raw.source || `plugin:${ctx.pluginId}`),
          };
        }

        function normalizeSessions(raw, ctx) {
          const list = Array.isArray(raw) ? raw : (Array.isArray(raw?.sessions) ? raw.sessions : []);
          const sessions = list.map(s => ({
            id: String(s.id || '').startsWith(`${ctx.pluginId}:`) ? String(s.id) : `${ctx.pluginId}:${String(s.id || '')}`,
            title: String(s.title || '未命名会话'),
            cwd: String(s.cwd || ''),
            source: String(s.source || raw?.name || ctx.pluginId),
            machine: String(s.machine || '本机'),
            lastAIReplyAt: normalizeDate(s.lastAIReplyAt),
            lastAIReplyPreview: s.lastAIReplyPreview != null ? String(s.lastAIReplyPreview).slice(0, 320) : null,
            openURL: s.openURL != null ? String(s.openURL) : null,
            openUnavailableReason: s.openUnavailableReason != null ? String(s.openUnavailableReason) : null,
            statusBadge: s.statusBadge != null ? String(s.statusBadge).slice(0, 80) : null,
            statusDetail: s.statusDetail != null ? String(s.statusDetail).slice(0, 160) : null,
          })).filter(s => s.id.length > ctx.pluginId.length + 1);

          return {
            status: String(raw?.status || `已连接（${sessions.length} 个会话）`),
            sessions,
          };
        }

        async function main() {
          const input = fs.readFileSync(0, 'utf8');
          const req = JSON.parse(input);
          const { action, entry, context, payload } = req;

          const mod = await import(pathToFileURL(entry).href);
          const plugin = resolvePluginExports(mod);

          if (action === 'manifest') {
            const m = plugin.manifest || {};
            const capabilities = Array.isArray(m.capabilities) ? [...m.capabilities] : [];
            if (!capabilities.length) {
              if (typeof plugin.fetchQuota === 'function') capabilities.push('quota');
              if (typeof plugin.scanSessions === 'function') capabilities.push('sessionSource');
              if (typeof plugin.enrichSessions === 'function') capabilities.push('sessionEnricher');
              if (!capabilities.length) capabilities.push('extension');
            }
            emit({
              ok: true,
              result: {
                id: m.id || null,
                name: m.name || null,
                version: m.version || '0.1.0',
                description: m.description || '',
                capabilities,
                openSchemes: Array.isArray(m.openSchemes) ? m.openSchemes.map(s => String(s).toLowerCase()) : [],
                optionsSchema: Array.isArray(m.optionsSchema) ? m.optionsSchema : [],
                hooks: {
                  fetchQuota: typeof plugin.fetchQuota === 'function',
                  scanSessions: typeof plugin.scanSessions === 'function',
                  searchSessions: typeof plugin.searchSessions === 'function',
                  openSession: typeof plugin.openSession === 'function',
                },
              },
            });
            return;
          }

          if (action === 'fetchQuota') {
            if (typeof plugin.fetchQuota !== 'function') {
              throw new Error('Plugin does not export fetchQuota(ctx)');
            }
            const raw = await plugin.fetchQuota(context);
            emit({ ok: true, result: normalizeQuota(raw, context) });
            return;
          }

          if (action === 'scanSessions') {
            if (typeof plugin.scanSessions !== 'function') {
              throw new Error('Plugin does not export scanSessions(ctx)');
            }
            const raw = await plugin.scanSessions(context);
            emit({ ok: true, result: normalizeSessions(raw, context) });
            return;
          }

          if (action === 'searchSessions') {
            if (typeof plugin.searchSessions !== 'function') {
              emit({ ok: true, result: { matchingIDs: [], warnings: [] } });
              return;
            }
            const raw = await plugin.searchSessions(context, String(payload?.query || ''));
            const matchingIDs = Array.isArray(raw?.matchingIDs)
              ? raw.matchingIDs.map(id => String(id).startsWith(`${context.pluginId}:`) ? String(id) : `${context.pluginId}:${String(id)}`)
              : [];
            const warnings = Array.isArray(raw?.warnings) ? raw.warnings.map(String) : [];
            emit({ ok: true, result: { matchingIDs, warnings } });
            return;
          }

          if (action === 'openSession') {
            if (typeof plugin.openSession !== 'function') {
              emit({ ok: true, result: { handled: false } });
              return;
            }
            const raw = await plugin.openSession(context, payload || {});
            emit({ ok: true, result: { handled: true, ok: raw?.ok !== false, error: raw?.error || null } });
            return;
          }

          throw new Error(`Unknown plugin action: ${action}`);
        }

        main().catch(err => {
          const message = err instanceof Error ? err.message : String(err);
          emit({ ok: false, error: message });
          process.exitCode = 1;
        });
        """#
}

public struct InspectedPluginHooks: Codable, Sendable, Equatable {
    public var fetchQuota: Bool
    public var scanSessions: Bool
    public var searchSessions: Bool
    public var openSession: Bool
}

public struct InspectedPluginManifest: Codable, Sendable, Equatable {
    public var id: String?
    public var name: String?
    public var version: String
    public var description: String
    public var capabilities: [PluginCapability]
    public var openSchemes: [String]
    public var optionsSchema: [PluginOptionField]
    public var hooks: InspectedPluginHooks
}
