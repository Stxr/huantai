import Foundation

/// Desktop launches do not inherit the user's shell PATH. Share runtime discovery across CLI clients.
public enum CLIEnvironment {
    public static func searchDirectories(in environment: [String: String]) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        directories += [
            home.appendingPathComponent(".bun/bin").path,
            home.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
        ]
        for nvmRoot in [
            home.appendingPathComponent(".local/share/nvm"),
            home.appendingPathComponent(".nvm/versions/node"),
        ] {
            directories +=
                ((try? FileManager.default.contentsOfDirectory(
                    at: nvmRoot, includingPropertiesForKeys: nil)) ?? [])
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .map { $0.appendingPathComponent("bin").path }
        }
        let fnmRoot = home.appendingPathComponent(".fnm/node-versions")
        directories +=
            ((try? FileManager.default.contentsOfDirectory(
                at: fnmRoot, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { $0.appendingPathComponent("installation/bin").path }
        directories += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return directories
    }

    public static func forExecutable(_ executable: URL, inheriting environment: [String: String]) -> [String:
        String]
    {
        var result = environment
        var seen = Set<String>()
        let directories = [executable.deletingLastPathComponent().path] + searchDirectories(in: environment)
        result["PATH"] = directories.filter { seen.insert($0).inserted }.joined(separator: ":")
        return result
    }
}
