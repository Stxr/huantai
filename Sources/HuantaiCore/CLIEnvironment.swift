import Foundation

/// Desktop launches do not inherit the user's shell PATH. Share runtime discovery across CLI clients.
enum CLIEnvironment {
    static func searchDirectories(in environment: [String: String]) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        directories += [
            home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin",
        ]
        let nvm = home.appendingPathComponent(".local/share/nvm")
        directories +=
            ((try? FileManager.default.contentsOfDirectory(at: nvm, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }.map {
                $0.appendingPathComponent("bin").path
            }
        directories += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return directories
    }

    static func forExecutable(_ executable: URL, inheriting environment: [String: String]) -> [String: String]
    {
        var result = environment
        var seen = Set<String>()
        let directories = [executable.deletingLastPathComponent().path] + searchDirectories(in: environment)
        result["PATH"] = directories.filter { seen.insert($0).inserted }.joined(separator: ":")
        return result
    }
}
