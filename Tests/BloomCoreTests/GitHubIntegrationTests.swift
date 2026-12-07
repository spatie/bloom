import Foundation
import Testing
@testable import BloomCore

@Suite("Project GitHub integration", .scratchDirectory)
struct GitHubIntegrationTests {
    @Test("only GitHub and configured Enterprise remotes enable gh", arguments: [
        ("git@github.com:acme/app.git", true),
        ("https://github.com/acme/app.git", true),
        ("ssh://git@ghe.example.com:2222/acme/app.git", true),
        ("https://ghe.example.com/acme/app.git", true),
        ("git@bitbucket.org:acme/app.git", false),
        ("https://gitlab.com/acme/app.git", false),
        ("https://github.attacker.example/acme/app.git", false),
        ("git@github-work:acme/app.git", false),
    ])
    func hosts(remote: String, enabled: Bool) {
        #expect((ForgeRouting.gitHubRemote(
            baseRemoteURL: remote, remoteURLs: [], enterpriseHosts: ["ghe.example.com"]
        ) != nil) == enabled)
    }

    @Test("no remote is local only, and a GitHub mirror still enables integration")
    func severalRemotes() {
        #expect(ForgeRouting.gitHubRemote(baseRemoteURL: nil, remoteURLs: []) == nil)
        let github = "git@github.com:acme/app.git"
        #expect(ForgeRouting.gitHubRemote(
            baseRemoteURL: "git@gitlab.com:acme/app.git", remoteURLs: [github]
        ) == github)
        #expect(ForgeRouting.gitHubRemote(
            baseRemoteURL: github, remoteURLs: ["https://github.com/other/app"]
        ) == github)
    }

    @Test("remote and project setting changes invalidate detection", .tags(.git))
    func refresh() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        #expect(await ForgeResolver.gitHubRemote(for: repo.path) == nil)
        try await Shell.check("git", ["remote", "add", "origin", "git@github.com:acme/app.git"], cwd: repo.path)
        #expect(await ForgeResolver.gitHubRemote(for: repo.path) != nil)
        try repo.write(".bloom/settings.local.toml", "[git]\ngithub_integration = \"off\"\n")
        #expect(await ForgeResolver.gitHubRemote(for: repo.path) == nil)
        try repo.write(".bloom/settings.local.toml", "[git]\ngithub_integration = \"auto\"\n")
        #expect(await ForgeResolver.gitHubRemote(for: repo.path) != nil)
        try await Shell.check("git", ["remote", "set-url", "origin", "git@bitbucket.org:acme/app.git"], cwd: repo.path)
        #expect(await ForgeResolver.gitHubRemote(for: repo.path) == nil)
    }

    @Test("Auto and Off survive a settings save")
    func settings() throws {
        let repo = TestScratch.unique("github-setting")
        try FileManager.default.createDirectory(atPath: repo, withIntermediateDirectories: true)
        for enabled in [false, true] {
            let before = SettingsLoader.load(repo: repo)
            var draft = RepoSettingsDraft(before)
            draft.gitHubIntegration = enabled
            _ = try SettingsWriter.write(draft.edits(comparedTo: before), repo: repo, settings: before)
            #expect(SettingsLoader.load(repo: repo).gitHubIntegration == enabled)
        }
    }

    @Test("non-GitHub branch loading never asks gh", .tags(.git), arguments: [
        "git@bitbucket.org:acme/app.git", "https://gitlab.com/acme/app.git",
    ])
    func localBranches(remote: String) async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try await Shell.check("git", ["remote", "add", "origin", remote], cwd: repo.path)
        try await Shell.check("git", ["branch", "local-feature"], cwd: repo.path)
        let options = await GitHub.$commandOverride.withValue({ _, _ in
            Issue.record("A non-GitHub project must never call gh")
            throw GitHubError("unexpected gh")
        }) {
            await WorkspaceCheckoutOptions.load(repoPath: repo.path, repoID: .new(), defaultBranch: "main")
        }
        #expect(options.branches.contains { $0.name == "local-feature" })
        #expect(options.failure == nil)
    }

    @Test("local branches publish before PR enrichment", .tags(.git))
    func progressiveBranches() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try await Shell.check("git", ["remote", "add", "origin", "https://github.com/acme/app.git"], cwd: repo.path)
        try await Shell.check("git", ["branch", "local-feature"], cwd: repo.path)
        let publications = CheckoutPublications()
        let enriched = await GitHub.$commandOverride.withValue({ _, _ in
            let local = await publications.options
            #expect(local.count == 1)
            #expect(local.first?.branches.contains { $0.name == "local-feature" } == true)
            #expect(local.first?.pullRequests.isEmpty == true)
            return ShellResult(status: 0, stdout: #"[{"number":7,"title":"Review me","headRefName":"local-feature"}]"#, stderr: "")
        }) {
            await WorkspaceCheckoutOptions.load(repoPath: repo.path, repoID: .new(), defaultBranch: "main") {
                await publications.append($0)
            }
        }
        #expect(enriched.pullRequests.map(\.title) == ["Review me"])
        #expect(enriched.pullRequests.map(\.headRefName) == ["local-feature"])
        #expect(enriched.branches.contains { $0.name == "main" })
    }

    @Test("a failed project keeps its local branches and is not retried", .tags(.git))
    func failedProject() async throws {
        let repo = try await TempRepo()
        defer { repo.cleanUp() }
        try await Shell.check("git", ["remote", "add", "origin", "https://github.com/acme/app.git"], cwd: repo.path)
        try await Shell.check("git", ["branch", "local-feature"], cwd: repo.path)
        let failed = await GitHub.$commandOverride.withValue({ _, _ in throw GitHubError("gh timed out") }) {
            await WorkspaceCheckoutOptions.load(repoPath: repo.path, repoID: .new(), defaultBranch: "main")
        }
        #expect(failed.failure == nil)
        #expect(failed.branches.contains { $0.name == "local-feature" })
        let retried = await GitHub.$commandOverride.withValue({ _, _ in
            Issue.record("A failed project must stay local for this session")
            throw GitHubError("unexpected retry")
        }) {
            await WorkspaceCheckoutOptions.load(repoPath: repo.path, repoID: .new(), defaultBranch: "main")
        }
        #expect(retried.failure == nil)
        #expect(retried.branches.contains { $0.name == "local-feature" })
    }
}

private actor CheckoutPublications {
    private(set) var options: [WorkspaceCheckoutOptions] = []
    func append(_ value: WorkspaceCheckoutOptions) { options.append(value) }
}
