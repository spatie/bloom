import Foundation

/// `GitHub` as a `ForgeClient`. It only forwards.
public enum GitHubForge: ForgeClient {
    public static func access(in directory: String) async -> GitHubAccess {
        guard await ForgeResolver.gitHubRemote(for: directory) != nil else { return .signedOut }
        guard Shell.which("gh") != nil else { return .notInstalled }
        // The project-scoped boundary applies host policy and the session failure latch.
        let result = try? await GitHub.run("gh", ["auth", "status"], cwd: directory, timeout: .seconds(3))
        return result?.ok == true ? .ready : .signedOut
    }

    public static func readPullRequest(for workspace: Workspace, maxAge: Duration) async -> PullRequestRead {
        await GitHub.readPullRequest(for: workspace, maxAge: maxAge)
    }

    public static func pullRequest(for workspace: Workspace, maxAge: Duration) async throws -> PullRequest? {
        try await GitHub.pullRequest(for: workspace, maxAge: maxAge)
    }

    public static func pullRequest(forBranch branch: String, worktree: String) async throws -> PullRequest? {
        try await GitHub.pullRequest(forBranch: branch, worktree: worktree)
    }

    public static func checks(for workspace: Workspace) async throws -> [CheckRun]? {
        try await GitHub.checks(for: workspace)
    }

    public static func markReadyForReview(_ pullRequest: PullRequest, worktree: String) async throws {
        try await GitHub.markReadyForReview(pullRequest, worktree: worktree)
    }

    public static func checkRunLog(
        _ target: CheckFailureHandoff.LogTarget, worktree: String
    ) async throws -> String {
        // A GitLab job's page, on a repository GitHub reports for: not a run gh can find.
        guard target.project == nil else { throw GitHubError("This check's log is not on GitHub.") }
        return try await GitHub.checkRunLog(target, worktree: worktree)
    }

    public static func openPullRequests(repoPath: String) async throws -> [PullRequestListing] {
        try await GitHub.openPullRequests(repoPath: repoPath)
    }

    public static func pullRequestSummary(number: Int, repoPath: String) async throws -> PullRequestListing {
        try await GitHub.pullRequestSummary(number: number, repoPath: repoPath)
    }

    public static func repositorySlug(repoPath: String) async -> String? {
        await GitHub.repositorySlug(repoPath: repoPath)
    }

    public static func checkoutPullRequest(number: Int, into worktree: String, localBranch: String) async throws {
        try await GitHub.checkoutPullRequest(number: number, into: worktree, localBranch: localBranch)
    }

    public static func createPullRequestFromCommits(
        worktree: String, base: String, title: String
    ) async throws -> PullRequest {
        try await GitHub.createPullRequestFromCommits(worktree: worktree, base: base, title: title)
    }

    public static func mergePullRequest(
        _ expected: PullRequest, into base: String, method: GitHub.MergeMethod,
        squashMessage: SquashCommitMessage?, worktree: String
    ) async throws -> DirectMergeOutcome {
        try await GitHub.mergePullRequest(
            expected, into: base, method: method, squashMessage: squashMessage, worktree: worktree
        )
    }
}
