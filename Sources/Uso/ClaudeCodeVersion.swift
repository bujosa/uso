import Foundation

/// The newest Claude Code installed on this Mac. Anthropic sends saved limit resets only to a recent Claude Code
/// client, so Uso names that version when it reads usage; without one it reads usage as itself.
enum ClaudeCodeVersion {
    static var installed: String? { newest(in: candidates()) }

    static var usageUserAgent: String {
        installed.map { "claude-cli/\($0) (external, cli)" } ?? AppVersion.userAgent
    }

    static func newest(in versions: [String]) -> String? {
        versions.compactMap { version -> (String, [Int])? in
            let parts = version.split(separator: ".").map { Int($0) }
            guard parts.count == 3, parts.allSatisfy({ $0 != nil }) else { return nil }
            return (version, parts.compactMap { $0 })
        }
        .max { $0.1.lexicographicallyPrecedes($1.1) }?.0
    }

    private static func candidates() -> [String] {
        let fileManager = FileManager.default
        var packages = [
            URL(fileURLWithPath: "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/package.json"),
            URL(fileURLWithPath: "/usr/local/lib/node_modules/@anthropic-ai/claude-code/package.json"),
        ]
        let nvm = Paths.file(".nvm", "versions", "node")
        for node in (try? fileManager.contentsOfDirectory(at: nvm, includingPropertiesForKeys: nil)) ?? [] {
            packages.append(
                node.appendingPathComponent("lib/node_modules/@anthropic-ai/claude-code/package.json"))
        }
        var versions = packages.compactMap { url -> String? in
            guard let data = try? Data(contentsOf: url), let root = JSON.object(from: data) else { return nil }
            return JSON.string(root["version"])
        }
        let native = Paths.file(".local", "share", "claude", "versions")
        versions += (try? fileManager.contentsOfDirectory(atPath: native.path)) ?? []
        return versions
    }
}
