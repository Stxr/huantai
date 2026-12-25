import Foundation

/// Installs, inspects, updates, and removes external JS/TS plugins (local file, local directory,
/// git / `github:owner/repo`, or `npm:<package>`), modeled after `magpie plugin add/rm/update`.
public struct ExternalPluginInstaller: Sendable {
    public let dataDirectory: URL
    public let host: ExternalPluginHost
    private let environment: [String: String]

    public init(
        dataDirectory: URL,
        host: ExternalPluginHost = ExternalPluginHost(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.dataDirectory = dataDirectory
        self.host = host
        self.environment = environment
    }

    public var pluginsDirectory: URL {
        dataDirectory.appendingPathComponent("plugins", isDirectory: true)
    }

    public func install(specifier rawSpecifier: String, reservedIDs: Set<String> = []) throws
        -> ExternalPluginRecord
    {
        let specifier = rawSpecifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !specifier.isEmpty else {
            throw PluginError.installFailed("请提供插件路径、Git 仓库（github:owner/repo）或 npm 包名。")
        }
        let fm = FileManager.default
        try fm.createDirectory(
            at: pluginsDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])

        let expanded = (specifier as NSString).expandingTildeInPath
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: expanded, isDirectory: &isDir) {
            let localURL = URL(fileURLWithPath: expanded).standardizedFileURL
            if isDir.boolValue {
                return try installLocalDirectory(localURL, source: specifier, reservedIDs: reservedIDs)
            } else {
                return try installLocalFile(localURL, source: specifier, reservedIDs: reservedIDs)
            }
        }
        if specifier.hasPrefix("github:") || specifier.hasPrefix("git+")
            || specifier.hasPrefix("https://") || specifier.hasPrefix("http://")
            || specifier.hasPrefix("git@") || specifier.hasSuffix(".git")
        {
            return try installGit(specifier: specifier, reservedIDs: reservedIDs)
        }
        return try installNPM(specifier: specifier, reservedIDs: reservedIDs)
    }

    public func remove(record: ExternalPluginRecord) throws {
        let fm = FileManager.default
        let target = URL(fileURLWithPath: record.installPath).standardizedFileURL
        let root = pluginsDirectory.standardizedFileURL.path + "/"
        // Only delete directories managed inside HUANTAI_HOME/plugins; never delete a user's external source path.
        if target.path.hasPrefix(root), fm.fileExists(atPath: target.path) {
            try fm.removeItem(at: target)
        }
    }

    private func installLocalFile(
        _ fileURL: URL,
        source: String,
        reservedIDs: Set<String>
    ) throws -> ExternalPluginRecord {
        let ext = fileURL.pathExtension.lowercased()
        guard ["js", "mjs", "cjs", "ts", "mts"].contains(ext) else {
            throw PluginError.installFailed("仅支持 .js、.mjs、.cjs、.ts、.mts 插件文件。")
        }
        let inspected = try host.inspectManifest(entry: fileURL, dataDirectory: dataDirectory)
        let id = try validatedPluginID(
            inspected.id ?? sanitizeID(fileURL.deletingPathExtension().lastPathComponent),
            reservedIDs: reservedIDs)
        let installDir = pluginsDirectory.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: installDir.path) { try fm.removeItem(at: installDir) }
        try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
        let entryName = "index.\(ext)"
        let destination = installDir.appendingPathComponent(entryName)
        try fm.copyItem(at: fileURL, to: destination)

        return ExternalPluginRecord(
            id: id,
            name: inspected.name ?? id,
            version: inspected.version,
            description: inspected.description,
            source: fileURL.path,
            sourceType: .localFile,
            installPath: installDir.path,
            entry: entryName,
            enabled: true,
            capabilities: inspected.capabilities,
            openSchemes: inspected.openSchemes,
            optionsSchema: inspected.optionsSchema)
    }

    private func installLocalDirectory(
        _ directoryURL: URL,
        source: String,
        reservedIDs: Set<String>
    ) throws -> ExternalPluginRecord {
        let (entryRelPath, packageMeta) = try resolveDirectoryEntry(in: directoryURL)
        let entryURL = directoryURL.appendingPathComponent(entryRelPath)
        let inspected = try host.inspectManifest(entry: entryURL, dataDirectory: dataDirectory)
        let id = try validatedPluginID(
            inspected.id ?? packageMeta.id ?? sanitizeID(directoryURL.lastPathComponent),
            reservedIDs: reservedIDs)
        let installDir = pluginsDirectory.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: installDir.path) { try fm.removeItem(at: installDir) }
        try fm.copyItem(at: directoryURL, to: installDir)

        return ExternalPluginRecord(
            id: id,
            name: inspected.name ?? packageMeta.name ?? id,
            version: inspected.version.isEmpty ? (packageMeta.version ?? "0.1.0") : inspected.version,
            description: inspected.description.isEmpty
                ? (packageMeta.description ?? "") : inspected.description,
            source: directoryURL.path,
            sourceType: .localDirectory,
            installPath: installDir.path,
            entry: entryRelPath,
            enabled: true,
            capabilities: inspected.capabilities,
            openSchemes: inspected.openSchemes,
            optionsSchema: inspected.optionsSchema)
    }

    private func installGit(specifier: String, reservedIDs: Set<String>) throws -> ExternalPluginRecord {
        let repoURL: String
        if specifier.hasPrefix("github:") {
            let slug = String(specifier.dropFirst("github:".count))
            guard slug.split(separator: "/").count == 2 else {
                throw PluginError.installFailed("github: 格式应为 github:owner/repo。")
            }
            repoURL = "https://github.com/\(slug).git"
        } else if specifier.hasPrefix("git+") {
            repoURL = String(specifier.dropFirst("git+".count))
        } else {
            repoURL = specifier
        }

        let staging = pluginsDirectory.appendingPathComponent(
            ".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try runTool("git", arguments: ["clone", "--depth", "1", repoURL, staging.path])
        try installDependenciesIfNeeded(in: staging)

        let (entryRelPath, packageMeta) = try resolveDirectoryEntry(in: staging)
        let inspected = try host.inspectManifest(
            entry: staging.appendingPathComponent(entryRelPath),
            dataDirectory: dataDirectory)
        let fallbackName = URL(string: repoURL)?.deletingPathExtension().lastPathComponent ?? "plugin"
        let id = try validatedPluginID(
            inspected.id ?? packageMeta.id ?? sanitizeID(fallbackName),
            reservedIDs: reservedIDs)

        let installDir = pluginsDirectory.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: installDir.path) { try fm.removeItem(at: installDir) }
        try fm.moveItem(at: staging, to: installDir)

        return ExternalPluginRecord(
            id: id,
            name: inspected.name ?? packageMeta.name ?? id,
            version: inspected.version.isEmpty ? (packageMeta.version ?? "0.1.0") : inspected.version,
            description: inspected.description.isEmpty
                ? (packageMeta.description ?? "") : inspected.description,
            source: specifier,
            sourceType: .git,
            installPath: installDir.path,
            entry: entryRelPath,
            enabled: true,
            capabilities: inspected.capabilities,
            openSchemes: inspected.openSchemes,
            optionsSchema: inspected.optionsSchema)
    }

    private func installNPM(specifier: String, reservedIDs: Set<String>) throws -> ExternalPluginRecord {
        let pkg = specifier.hasPrefix("npm:") ? String(specifier.dropFirst("npm:".count)) : specifier
        guard !pkg.isEmpty, !pkg.hasPrefix("-") else {
            throw PluginError.installFailed("无效的 npm 包名：\(specifier)")
        }

        let staging = pluginsDirectory.appendingPathComponent(
            ".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("{\"private\":true}\n".utf8)
            .write(to: staging.appendingPathComponent("package.json"))
        try runTool(
            "npm", arguments: ["install", "--omit=dev", "--no-audit", "--no-fund", pkg], cwd: staging)

        let nodeModules = staging.appendingPathComponent("node_modules", isDirectory: true)
        // Strip version tag from package name (e.g. @scope/pkg@1.0.0 -> @scope/pkg, pkg@latest -> pkg)
        let pkgDirName = stripNPMVersion(pkg)
        let installedPkgDir = nodeModules.appendingPathComponent(pkgDirName, isDirectory: true)
        guard FileManager.default.fileExists(atPath: installedPkgDir.path) else {
            throw PluginError.installFailed("npm 安装完成但未找到包目录：\(pkgDirName)")
        }

        let (pkgEntry, packageMeta) = try resolveDirectoryEntry(in: installedPkgDir)
        let relEntryFromStaging = "node_modules/\(pkgDirName)/\(pkgEntry)"
        let inspected = try host.inspectManifest(
            entry: staging.appendingPathComponent(relEntryFromStaging),
            dataDirectory: dataDirectory)
        let id = try validatedPluginID(
            inspected.id ?? packageMeta.id ?? sanitizeID(pkgDirName),
            reservedIDs: reservedIDs)

        let installDir = pluginsDirectory.appendingPathComponent(id, isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: installDir.path) { try fm.removeItem(at: installDir) }
        try fm.moveItem(at: staging, to: installDir)

        return ExternalPluginRecord(
            id: id,
            name: inspected.name ?? packageMeta.name ?? id,
            version: inspected.version.isEmpty ? (packageMeta.version ?? "0.1.0") : inspected.version,
            description: inspected.description.isEmpty
                ? (packageMeta.description ?? "") : inspected.description,
            source: specifier,
            sourceType: .npm,
            installPath: installDir.path,
            entry: relEntryFromStaging,
            enabled: true,
            capabilities: inspected.capabilities,
            openSchemes: inspected.openSchemes,
            optionsSchema: inspected.optionsSchema)
    }

    private func installDependenciesIfNeeded(in directory: URL) throws {
        let pkgURL = directory.appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: pkgURL),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let deps = obj["dependencies"] as? [String: Any], !deps.isEmpty
        else { return }
        try runTool("npm", arguments: ["install", "--omit=dev", "--no-audit", "--no-fund"], cwd: directory)
    }

    private struct PackageMeta {
        var id: String?
        var name: String?
        var version: String?
        var description: String?
    }

    private func resolveDirectoryEntry(in directory: URL) throws -> (String, PackageMeta) {
        let fm = FileManager.default
        var meta = PackageMeta()
        var declaredEntry: String?

        let huantaiManifestURL = directory.appendingPathComponent("huantai-plugin.json")
        if let data = try? Data(contentsOf: huantaiManifestURL),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            meta.id = obj["id"] as? String
            meta.name = obj["name"] as? String
            meta.version = obj["version"] as? String
            meta.description = obj["description"] as? String
            declaredEntry = obj["entry"] as? String ?? obj["main"] as? String
        }

        let packageJSONURL = directory.appendingPathComponent("package.json")
        if let data = try? Data(contentsOf: packageJSONURL),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            let huantaiSection = obj["huantai"] as? [String: Any]
            meta.id = meta.id ?? (huantaiSection?["id"] as? String)
            meta.name = meta.name ?? (huantaiSection?["name"] as? String) ?? (obj["name"] as? String)
            meta.version = meta.version ?? (obj["version"] as? String)
            meta.description = meta.description ?? (obj["description"] as? String)
            declaredEntry = declaredEntry ?? (huantaiSection?["entry"] as? String) ?? (obj["main"] as? String)
        }

        var candidates: [String] = []
        if let declaredEntry, !declaredEntry.isEmpty {
            candidates.append(declaredEntry)
        }
        candidates += ["index.ts", "index.mts", "index.mjs", "index.js", "src/index.ts", "src/index.js"]

        for candidate in candidates {
            let resolved = directory.appendingPathComponent(candidate).standardizedFileURL
            guard resolved.path.hasPrefix(directory.standardizedFileURL.path + "/"),
                fm.fileExists(atPath: resolved.path)
            else { continue }
            return (candidate, meta)
        }
        throw PluginError.installFailed("插件目录中未找到入口文件（index.ts / index.mjs / index.js 或 package.json main）。")
    }

    private func validatedPluginID(_ raw: String, reservedIDs: Set<String>) throws -> String {
        let id = sanitizeID(raw)
        guard PluginManifest.isValidID(id) else {
            throw PluginError.invalidManifest("插件 ID「\(raw)」不合法，仅允许小写字母、数字及 ._-。")
        }
        guard !reservedIDs.contains(id) else {
            throw PluginError.duplicatePluginID(id)
        }
        return id
    }

    private func sanitizeID(_ raw: String) -> String {
        let lower = raw.lowercased()
        let chars = lower.map {
            ($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".")) ? $0 : "-"
        }
        let collapsed = String(chars).split(separator: "-").joined(separator: "-")
        return collapsed.trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
    }

    private func stripNPMVersion(_ spec: String) -> String {
        if spec.hasPrefix("@") {
            let parts = spec.dropFirst().split(separator: "@", maxSplits: 1)
            return "@" + String(parts[0])
        }
        return String(spec.split(separator: "@", maxSplits: 1)[0])
    }

    private func runTool(_ tool: String, arguments: [String], cwd: URL? = nil) throws {
        guard let executable = findTool(tool) else {
            throw PluginError.installFailed("未找到 \(tool) 命令，请确认已安装并在 PATH 中。")
        }
        let process = Process()
        let errPipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = CLIEnvironment.forExecutable(executable, inheriting: environment)
        if let cwd { process.currentDirectoryURL = cwd }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errData = (try? errPipe.fileHandleForReading.read(upToCount: 4096)) ?? Data()
            let message = String(decoding: errData, as: UTF8.self).trimmingCharacters(
                in: .whitespacesAndNewlines)
            throw PluginError.installFailed(
                "\(tool) 执行失败：\(message.isEmpty ? "退出码 \(process.terminationStatus)" : String(message.prefix(300)))"
            )
        }
    }

    private func findTool(_ name: String) -> URL? {
        for dir in CLIEnvironment.searchDirectories(in: environment) {
            let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
