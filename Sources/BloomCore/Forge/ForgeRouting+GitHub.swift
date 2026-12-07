import Foundation

extension ForgeRouting {
    /// Prefer origin, but a GitHub mirror is still positive evidence. Host names are exact:
    /// `github.example.net` is not Enterprise merely because somebody named it that way.
    public static func gitHubRemote(
        baseRemoteURL: String?, remoteURLs: [String], enterpriseHosts: Set<String> = []
    ) -> String? {
        ([baseRemoteURL].compactMap { $0 } + remoteURLs).first { remote in
            guard let host = GitHub.repositoryHost(remote) else { return false }
            return host == "github.com" || enterpriseHosts.contains(host)
        }
    }
}

extension ForgeResolver {
    public static func gitHubRemote(for directory: String) async -> String? {
        await ProjectGitHub.shared.remote(for: directory)
    }
}

/// One policy for every project-scoped gh command, shared by all its worktrees. A failed
/// integration stays quiet until the next launch, independently of remote/settings invalidation.
actor ProjectGitHub {
    static let shared = ProjectGitHub()
    static var hostsFile: String {
        let environment = ProcessInfo.processInfo.environment
        let configHome = environment["XDG_CONFIG_HOME"] ?? "\(NSHomeDirectory())/.config"
        return "\(environment["GH_CONFIG_DIR"] ?? "\(configHome)/gh")/hosts.yml"
    }

    static var configuredHosts: Set<String> {
        enterpriseHosts(contents: (try? String(contentsOfFile: hostsFile, encoding: .utf8)) ?? "")
    }

    private struct Entry {
        let files: [String]
        let contents: [Data?]
        let remote: String?
    }
    private var entries: [String: Entry] = [:]
    private var failures: Set<String> = []

    static func project(_ directory: String) -> String {
        let paths = Git.repositoryPaths(in: directory)
        return ForgeResolver.mainCheckout(paths) ?? directory
    }

    func failed(in directory: String) {
        failures.insert(Self.project(directory))
    }

    func remote(for directory: String) async -> String? {
        let project = Self.project(directory)
        guard !failures.contains(project) else { return nil }
        if let entry = entries[project], entry.contents == Self.contents(of: entry.files) {
            return entry.remote
        }

        let environment = ProcessInfo.processInfo.environment
        let configHome = environment["XDG_CONFIG_HOME"] ?? "\(NSHomeDirectory())/.config"
        let hostsFile = Self.hostsFile
        let paths = Git.repositoryPaths(in: directory)
        var files = ["\(NSHomeDirectory())/.gitconfig", "\(configHome)/git/config", hostsFile]
            + SettingsLoader.candidatePaths(repo: project)
        if let paths {
            files += ["\(paths.commonDirectory)/config", "\(paths.gitDirectory)/config.worktree"]
        }
        // Includes may hold the remotes. Remember their origins too, not just .git/config.
        if let config = try? await Git.check(["config", "--show-origin", "--list", "--includes"], in: directory) {
            files += config.lines.compactMap { line in
                guard line.hasPrefix("file:"), let tab = line.firstIndex(of: "\t") else { return nil }
                let path = String(line[line.index(line.startIndex, offsetBy: 5)..<tab])
                return (path as NSString).isAbsolutePath ? path : "\(directory)/\(path)"
            }
        }
        files = Array(Set(files)).sorted()
        let before = Self.contents(of: files)
        let settings = SettingsLoader.load(repo: project)
        let remotes = (try? await Git.check(["remote", "-v"], in: directory))?.lines ?? []
        let urls = remotes.sorted { lhs, rhs in
            let left = lhs.hasPrefix("origin\t"), right = rhs.hasPrefix("origin\t")
            return left != right ? left : lhs < rhs
        }.compactMap { $0.split(whereSeparator: \.isWhitespace).dropFirst().first.map(String.init) }
        let remote = settings.gitHubIntegration ? ForgeRouting.gitHubRemote(
            baseRemoteURL: urls.first, remoteURLs: urls,
            enterpriseHosts: Self.configuredHosts
        ) : nil
        guard before == Self.contents(of: files) else { return await self.remote(for: directory) }
        entries[project] = Entry(files: files, contents: before, remote: remote)
        return failures.contains(project) ? nil : remote
    }

    /// gh's hosts.yml uses top-level host keys. No auth command, token values or YAML logging.
    static func enterpriseHosts(contents: String) -> Set<String> {
        var hosts = Set(contents.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            guard line.first?.isWhitespace == false, line.hasSuffix(":"), !line.hasPrefix("#") else { return nil }
            return line.dropLast().trimmingCharacters(in: CharacterSet(charactersIn: "\"' ")).lowercased()
        })
        if let host = ProcessInfo.processInfo.environment["GH_HOST"], !host.isEmpty { hosts.insert(host.lowercased()) }
        return hosts
    }

    private static func contents(of files: [String]) -> [Data?] {
        files.map { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
    }
}
