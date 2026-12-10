import Foundation
import Testing
@testable import BloomCore

@Suite("Agent account profiles", .tags(.persistence), .scratchDirectory)
struct AgentAccountProfileTests {
    @Test("Renaming an account keeps its id, its home and its bindings, and refuses a taken name")
    func rename() async throws {
        let store = try makeTestStore("agent-account-rename")
        let repo = try await store.upsert(Repo(name: "client", path: TestScratch.unique("repo")))
        let azur = try await store.createAgentAccountProfile(kind: .claudeCode, name: "Azur")
        let other = try await store.createAgentAccountProfile(kind: .claudeCode, name: "Other")
        try await store.setDefaultAccount(azur.id, for: repo.id, kind: .claudeCode)

        let renamed = try await store.renameAgentAccountProfile(id: azur.id, to: "  recrutement ")
        let recased = try await store.renameAgentAccountProfile(id: azur.id, to: "Recrutement")
        await #expect(throws: AgentAccountProfileError.duplicateName) {
            try await store.renameAgentAccountProfile(id: azur.id, to: "other")
        }
        await #expect(throws: AgentAccountProfileError.invalidNameOrProvider) {
            try await store.renameAgentAccountProfile(id: azur.id, to: "   ")
        }
        await #expect(throws: AgentAccountProfileError.unknownProfile) {
            try await store.renameAgentAccountProfile(id: .new(), to: "Anything")
        }

        #expect(renamed.id == azur.id)
        #expect(renamed.name == "recrutement")
        #expect(recased.name == "Recrutement")
        #expect(store.agentAccountHome(renamed) == store.agentAccountHome(azur))
        #expect(try await store.defaultAccount(for: repo.id, kind: .claudeCode) == azur.id)
        #expect(try await store.agentAccountProfiles().map(\.name) == ["Recrutement", other.name])
    }

    @Test("A session keeps its first account when its project default changes")
    func sessionBinding() async throws {
        let store = try makeTestStore("agent-accounts")
        let repo = try await store.upsert(Repo(name: "client", path: TestScratch.unique("repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "work", branch: "work", path: TestScratch.unique("work"),
            baseBranch: "main"
        ))
        var session = Session(workspaceID: workspace.id, title: "Chat")
        session.agentKind = .codex
        session = try await store.upsert(session)

        let first = try await store.createAgentAccountProfile(kind: .codex, name: "Client A")
        let second = try await store.createAgentAccountProfile(kind: .codex, name: "Client B")
        try await store.setDefaultAccount(first.id, for: repo.id, kind: .codex)
        let launched = try await store.accountForLaunch(session: session)
        try await store.setDefaultAccount(second.id, for: repo.id, kind: .codex)
        let resumed = try await store.accountForLaunch(session: session)

        #expect(launched?.id == first.id)
        #expect(resumed?.id == first.id)
        #expect(try await store.agentAccountProfiles().count == 2)
    }

    @Test("Previewing a session's account picks what launch would, without binding it")
    func previewDoesNotBind() async throws {
        let store = try makeTestStore("agent-account-preview")
        let repo = try await store.upsert(Repo(name: "client", path: TestScratch.unique("repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "work", branch: "work", path: TestScratch.unique("work"),
            baseBranch: "main"
        ))
        let session = try await store.upsert(Session(workspaceID: workspace.id, title: "Chat"))
        let first = try await store.createAgentAccountProfile(kind: .claudeCode, name: "Client A")
        let second = try await store.createAgentAccountProfile(kind: .claudeCode, name: "Client B")

        try await store.setDefaultAccount(first.id, for: repo.id, kind: .claudeCode)
        let previewed = try await store.accountForPreview(session: session)
        let projectDefault = try await store.defaultAccountProfile(for: repo.id, kind: .claudeCode)
        try await store.setDefaultAccount(second.id, for: repo.id, kind: .claudeCode)
        let launched = try await store.accountForLaunch(session: session)
        let previewedAfterLaunch = try await store.accountForPreview(session: session)
        try await store.setDefaultAccount(first.id, for: repo.id, kind: .claudeCode)
        let previewedOnceBound = try await store.accountForPreview(session: session)

        #expect(previewed?.id == first.id)
        #expect(projectDefault?.id == first.id)
        // Had the preview bound the session, launch would still have picked the first account.
        #expect(launched?.id == second.id)
        #expect(previewedAfterLaunch?.id == second.id)
        #expect(previewedOnceBound?.id == second.id)
    }

    @Test("Moving a chat to another account rebinds it, and back to the default login")
    func rebindsSession() async throws {
        let store = try makeTestStore("agent-account-rebind")
        let repo = try await store.upsert(Repo(name: "client", path: TestScratch.unique("repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "work", branch: "work", path: TestScratch.unique("work"),
            baseBranch: "main"
        ))
        let session = try await store.upsert(Session(workspaceID: workspace.id, title: "Chat"))
        let spent = try await store.createAgentAccountProfile(kind: .claudeCode, name: "Spent")
        let spare = try await store.createAgentAccountProfile(kind: .claudeCode, name: "Spare")
        let codex = try await store.createAgentAccountProfile(kind: .codex, name: "Codex")
        try await store.setDefaultAccount(spent.id, for: repo.id, kind: .claudeCode)
        _ = try await store.accountForLaunch(session: session)

        try await store.bindAccount(spare.id, to: session)
        let moved = try await store.accountForLaunch(session: session)
        try await store.bindAccount(nil, to: session)
        let backToDefault = try await store.accountForLaunch(session: session)

        #expect(moved?.id == spare.id)
        #expect(backToDefault == nil)
        await #expect(throws: AgentAccountProfileError.self) {
            try await store.bindAccount(codex.id, to: session)
        }
        // The project default is untouched, so new chats still start on it.
        #expect(try await store.defaultAccount(for: repo.id, kind: .claudeCode) == spent.id)
    }

    @Test("Profiles isolate their home and inherited API key")
    func environment() {
        let environment = AgentAccountEnvironment.applying(
            kind: .codex, home: "/tmp/client", to: ["OPENAI_API_KEY": "old", "PATH": "/bin"]
        )
        #expect(environment["CODEX_HOME"] == "/tmp/client")
        #expect(environment["OPENAI_API_KEY"] == nil)
        #expect(environment["PATH"] == "/bin")
        #expect(AgentAccountEnvironment.shellArguments(kind: .codex, home: "/tmp/client")
            .contains("CODEX_HOME=/tmp/client"))
        #expect(AgentAccountEnvironment.applying(
            kind: .claudeCode, home: "/tmp/claude", to: ["CLAUDE_CODE_OAUTH_TOKEN": "old"]
        )["CLAUDE_CODE_OAUTH_TOKEN"] == nil)
        #expect(AgentAccountEnvironment.shellArguments(kind: .grok, home: "/tmp/grok")
            .contains("GROK_HOME=/tmp/grok"))
    }

    @Test("A local project default selects its provider and model")
    func projectModel() async throws {
        let store = try makeTestStore("agent-project-default")
        let repoID = RepoID.new()
        try await store.setProjectAgentDefaults(
            for: repoID, model: "gpt-6.1-sol", effort: "medium", kind: .codex
        )
        var shared = RepoSettings()
        shared.defaultModel = "opus"
        let project = try await store.applyingProjectAgentDefaults(to: shared, for: repoID)
        let resolved = ComposerDefaults.resolve(repo: project, app: AppDefaults())

        #expect(resolved.backend == .codex)
        #expect(resolved.model == "gpt-6.1-sol")
        #expect(resolved.effort == "medium")
    }

    @Test("Removing an unused profile clears project choices and local files")
    func removesUnusedProfile() async throws {
        let store = try makeTestStore("remove-agent-account")
        let profile = try await store.createAgentAccountProfile(kind: .claudeCode, name: "Old client")
        let home = store.agentAccountHome(profile)
        let repoID = RepoID.new()
        try await store.setDefaultAccount(profile.id, for: repoID, kind: .claudeCode)

        try await store.removeAgentAccountProfile(id: profile.id)

        #expect(try await store.agentAccountProfiles().isEmpty)
        #expect(try await store.defaultAccount(for: repoID, kind: .claudeCode) == nil)
        #expect(!FileManager.default.fileExists(atPath: home))
    }

    @Test("A profile used by a saved conversation cannot be removed")
    func refusesBoundProfile() async throws {
        let store = try makeTestStore("bound-agent-account")
        let repo = try await store.upsert(Repo(name: "client", path: TestScratch.unique("repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "work", branch: "work", path: TestScratch.unique("work"),
            baseBranch: "main"
        ))
        let session = try await store.upsert(Session(workspaceID: workspace.id, title: "Chat"))
        let profile = try await store.createAgentAccountProfile(kind: .claudeCode, name: "Client")
        try await store.setDefaultAccount(profile.id, for: repo.id, kind: .claudeCode)
        _ = try await store.accountForLaunch(session: session)

        do {
            try await store.removeAgentAccountProfile(id: profile.id)
            Issue.record("A bound profile was removed")
        } catch AgentAccountProfileError.inUse(let count) {
            #expect(count == 1)
        }
        #expect(try await store.agentAccountProfiles().contains(profile))
    }
}
