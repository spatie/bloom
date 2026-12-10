import Foundation
import Testing
@testable import BloomCore

/// `reference_list`, `reference_add`, `reference_update` and `reference_remove`.
///
/// Store only, exactly as the tools are: the band hears about a write through the update hook, the
/// way the quick prompt panel does, so nothing here needs a window.
@Suite("reference tools", .tags(.persistence), .scratchDirectory)
struct WorkspaceReferenceToolTests {
    private func request(_ arguments: [String: JSONValue] = [:]) -> MCPRequest {
        MCPRequest(id: .number(1), method: "reference", params: .object(arguments))
    }

    private func seed(_ store: Store) async throws -> Workspace {
        let repo = try await store.upsert(Repo(name: "bloom", path: TestScratch.unique("repo")))
        return try await store.upsert(Workspace(
            repoID: repo.id, name: "refs", branch: "bloom/refs-\(UUID().uuidString)",
            path: TestScratch.unique("worktree"), baseBranch: "main"
        ))
    }

    private func agent(_ workspace: Workspace) -> BridgeIdentity {
        BridgeIdentity(sessionID: SessionID("s-1"), workspaceID: workspace.id, role: .workspace)
    }

    private func answer(_ result: BridgeToolResult) throws -> JSONValue {
        try #require(JSONValue.parse(result.text))
    }

    /// The JSON out of a fenced answer: the lines between the two markers.
    private func fenced(_ result: BridgeToolResult) throws -> JSONValue {
        let lines = result.text.split(separator: "\n", omittingEmptySubsequences: false)
        let open = try #require(lines.firstIndex { $0 == BridgeUntrustedText.opening[...] })
        let close = try #require(lines.lastIndex { $0 == BridgeUntrustedText.closing[...] })
        return try #require(JSONValue.parse(lines[(open + 1)..<close].joined(separator: "\n")))
    }

    // MARK: - Who may call them

    @Test("a workspace agent sees the four, and the owner's own client sees none")
    func roleGate() {
        let names = ["reference_add", "reference_list", "reference_remove", "reference_update"]
        #expect(BridgeToolbox.standard.tools(for: .workspace).map(\.name).filter { $0.hasPrefix("reference_") } == names)
        #expect(BridgeToolbox.standard.tools(for: .owner).map(\.name).filter { $0.hasPrefix("reference_") }.isEmpty)
    }

    @Test("all four are self-approved, so an unattended turn is not hung on a bookmark")
    func selfApproved() {
        for name in ["reference_add", "reference_list", "reference_remove", "reference_update"] {
            #expect(BridgeToolApproval.selfApproved.contains(name))
        }
    }

    @Test("a connection standing in no workspace is refused with the shared sentence")
    func refusesTheOwnersClient() async throws {
        let store = try makeTestStore("reference-tools")
        let result = await WorkspaceReferenceAddTool().call(
            request(["title": .string("x")]), as: .owner, store: store
        )
        #expect(result.isError)
        #expect(result.text == BridgeWorkspaceScope.refusal(tool: "reference_add", doing: "saves a reference in"))
    }

    // MARK: - add and list

    @Test("add saves a reference, infers its kind, and list reads it back fenced as data")
    func addThenList() async throws {
        let store = try makeTestStore("reference-tools")
        let workspace = try await seed(store)

        let added = await WorkspaceReferenceAddTool().call(
            request([
                "title": .string("Task: export PDF"),
                "url": .string("https://app.clickup.com/t/86abc"),
                "detail": .string("owner: Sam"),
            ]),
            as: agent(workspace), store: store
        )
        #expect(!added.isError)
        let body = try answer(added)
        #expect(body["outcome"] == .string("added"))
        #expect(body["reference"]?["kind"] == .string("task"))
        #expect(body["reference"]?["source"] == .string("agent"))

        let listed = await WorkspaceReferenceListTool().call(request(), as: agent(workspace), store: store)
        #expect(listed.text.contains(BridgeUntrustedText.opening))
        let rows = try fenced(listed)["references"]?.arrayValue
        #expect(rows?.count == 1)
        #expect(rows?.first?["title"] == .string("Task: export PDF"))
    }

    @Test("a list holding only the owner's rows is not fenced")
    func ownersRowsAreNotFenced() async throws {
        let store = try makeTestStore("reference-tools")
        let workspace = try await seed(store)
        _ = try await store.addReference(
            .init(title: "Mine", url: "https://example.com/m"), workspaceID: workspace.id, by: .owner
        )

        let listed = await WorkspaceReferenceListTool().call(request(), as: agent(workspace), store: store)
        #expect(!listed.text.contains(BridgeUntrustedText.opening))
        #expect(try answer(listed)["count"] == .integer(1))
    }

    @Test("an empty workspace lists nothing, plainly")
    func emptyList() async throws {
        let store = try makeTestStore("reference-tools")
        let workspace = try await seed(store)

        let listed = await WorkspaceReferenceListTool().call(request(), as: agent(workspace), store: store)
        #expect(!listed.isError)
        #expect(try answer(listed)["count"] == .integer(0))
    }

    @Test("adding the same link twice says it updated rather than adding a second")
    func addTwice() async throws {
        let store = try makeTestStore("reference-tools")
        let workspace = try await seed(store)
        let call = request(["title": .string("Staging"), "url": .string("https://staging.example.com/")])

        _ = await WorkspaceReferenceAddTool().call(call, as: agent(workspace), store: store)
        let again = await WorkspaceReferenceAddTool().call(
            request(["title": .string("Staging (acceptance)"), "url": .string("https://staging.example.com")]),
            as: agent(workspace), store: store
        )
        #expect(try answer(again)["outcome"] == .string("updated"))
        #expect(try await store.references(workspaceID: workspace.id).count == 1)
    }

    // MARK: - What is refused

    @Test("a blank title, an unknown kind and an address with a password are each refused with a reason")
    func refusals() async throws {
        let store = try makeTestStore("reference-tools")
        let workspace = try await seed(store)
        let tool = WorkspaceReferenceAddTool()

        let blank = await tool.call(request(["title": .string("  ")]), as: agent(workspace), store: store)
        #expect(blank.isError)
        #expect(blank.text.contains("title"))

        let kind = await tool.call(
            request(["title": .string("x"), "kind": .string("bookmark")]), as: agent(workspace), store: store
        )
        #expect(kind.isError)
        #expect(kind.text.contains("merge_request"))

        let secret = await tool.call(
            request(["title": .string("x"), "url": .string("https://admin:hunter2@example.com/")]),
            as: agent(workspace), store: store
        )
        #expect(secret.isError)
        #expect(secret.text.contains("user name or password"))
        #expect(!secret.text.contains("hunter2"))

        #expect(try await store.references(workspaceID: workspace.id).isEmpty)
    }

    @Test("the description says the secrets limit is the model's to keep")
    func descriptionStatesTheLimit() {
        for handler in [WorkspaceReferenceAddTool().tool, WorkspaceReferenceUpdateTool().tool] {
            #expect(handler.description.contains("Never put a password"))
            #expect(handler.description.contains("the limit is yours to keep"))
        }
    }

    // MARK: - update and remove

    @Test("update answers with the previous row, and an agent cannot change the owner's row")
    func updateAndOwnership() async throws {
        let store = try makeTestStore("reference-tools")
        let workspace = try await seed(store)
        let theirs = try await store.addReference(
            .init(title: "Agent", url: "https://example.com/a"), workspaceID: workspace.id, by: .agent
        )
        let mine = try await store.addReference(
            .init(title: "Owner", url: "https://example.com/o"), workspaceID: workspace.id, by: .owner
        )
        guard case .added(let agentRow) = theirs, case .added(let ownerRow) = mine else {
            Issue.record("seed did not add")
            return
        }

        let changed = await WorkspaceReferenceUpdateTool().call(
            request(["id": .string(agentRow.id.rawValue), "title": .string("Agent, corrected")]),
            as: agent(workspace), store: store
        )
        let body = try answer(changed)
        #expect(body["reference"]?["title"] == .string("Agent, corrected"))
        #expect(body["previous"]?["title"] == .string("Agent"))

        let refused = await WorkspaceReferenceUpdateTool().call(
            request(["id": .string(ownerRow.id.rawValue), "title": .string("Overwritten")]),
            as: agent(workspace), store: store
        )
        #expect(refused.isError)
        #expect(refused.text.contains("written by the owner"))

        let nothing = await WorkspaceReferenceUpdateTool().call(
            request(["id": .string(agentRow.id.rawValue)]), as: agent(workspace), store: store
        )
        #expect(nothing.isError)
    }

    @Test("remove answers with the whole row, and an unknown id lists the ids there are")
    func removeAndUnknownID() async throws {
        let store = try makeTestStore("reference-tools")
        let workspace = try await seed(store)
        guard case .added(let row) = try await store.addReference(
            .init(title: "Staging", url: "https://staging.example.com/"), workspaceID: workspace.id, by: .agent
        ) else {
            Issue.record("seed did not add")
            return
        }

        let missing = await WorkspaceReferenceRemoveTool().call(
            request(["id": .string("nope")]), as: agent(workspace), store: store
        )
        #expect(missing.isError)
        #expect(missing.text.contains(row.id.rawValue))

        let removed = await WorkspaceReferenceRemoveTool().call(
            request(["id": .string(row.id.rawValue)]), as: agent(workspace), store: store
        )
        let body = try answer(removed)
        #expect(body["removed"]?["url"] == .string("https://staging.example.com/"))
        #expect(try await store.references(workspaceID: workspace.id).isEmpty)

        let back = await WorkspaceReferenceAddTool().call(
            request(["title": .string("Staging"), "url": .string("https://staging.example.com/")]),
            as: agent(workspace), store: store
        )
        #expect(try answer(back)["outcome"] == .string("restored"))
        #expect(try answer(back)["reference"]?["id"] == .string(row.id.rawValue))
    }
}
