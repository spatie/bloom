import Testing
import Foundation
@testable import BloomCore

/// A workspace on hold comes back on its own once anybody sends it a message, because the next
/// move has come back to it.
@Suite("Workspace on hold", .tags(.persistence), .scratchDirectory)
struct WorkspaceOnHoldTests {
    private func seed(_ store: Store, name: String) async throws -> (Workspace, Session) {
        let repo = try await store.upsert(Repo(name: name, path: TestScratch.unique("repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: name, branch: "feature/\(name)",
            path: TestScratch.unique("worktree"), baseBranch: "main"
        ))
        try await store.update(workspaceID: workspace.id) { $0.onHold = true }
        let session = try await store.upsert(Session(workspaceID: workspace.id, title: "Chat"))
        return (workspace, session)
    }

    @Test("the mark is stored")
    func theMarkIsStored() async throws {
        let store = try makeTestStore("on-hold")
        let (workspace, _) = try await seed(store, name: "held")

        let stored = try #require(try await store.workspace(id: workspace.id))
        #expect(stored.onHold)
    }

    @Test("a message takes its own workspace off hold and no other")
    func aMessageTakesItsWorkspaceOffHold() async throws {
        let store = try makeTestStore("on-hold")
        let (spoken, session) = try await seed(store, name: "spoken")
        let (other, _) = try await seed(store, name: "other")

        try await store.enqueueDelivery(Delivery(targetSessionID: session.id, body: "carry on"))

        #expect(try await store.workspace(id: spoken.id)?.onHold == false)
        #expect(try await store.workspace(id: other.id)?.onHold == true)
    }

    @Test("the store dates a hold, keeps the date through other writes, and drops it with the mark")
    func theHoldIsDated() async throws {
        let store = try makeTestStore("on-hold")
        let (held, session) = try await seed(store, name: "dated")
        let stamped = try #require(try await store.workspace(id: held.id)?.onHoldAt)

        try await store.update(workspaceID: held.id) { $0.name = "renamed" }
        #expect(try await store.workspace(id: held.id)?.onHoldAt == stamped)

        try await store.enqueueDelivery(Delivery(targetSessionID: session.id, body: "carry on"))
        #expect(try await store.workspace(id: held.id)?.onHoldAt == nil)
    }

    @Test("a message that cannot be queued leaves its workspace on hold")
    func aRefusedMessageKeepsTheHold() async throws {
        let store = try makeTestStore("on-hold")
        let (held, session) = try await seed(store, name: "held")
        let first = try await store.enqueueDelivery(Delivery(targetSessionID: session.id, body: "first"))
        try await store.update(workspaceID: held.id) { $0.onHold = true }

        await #expect(throws: (any Error).self) {
            try await store.enqueueDelivery(Delivery(id: first.id, targetSessionID: session.id, body: "again"))
        }

        #expect(try await store.workspace(id: held.id)?.onHold == true)
    }

    @Test("a message takes its own project-free conversation off hold and no other")
    func aMessageTakesItsConversationOffHold() async throws {
        let store = try makeTestStore("on-hold")
        let spoken = try await store.upsert(Session(workspaceID: nil, title: "Spoken"))
        let other = try await store.upsert(Session(workspaceID: nil, title: "Other"))
        try await store.setSetting(ConversationListing.onHoldKey(spoken.id), "1")
        try await store.setSetting(ConversationListing.onHoldKey(other.id), "1")

        try await store.enqueueDelivery(Delivery(targetSessionID: spoken.id, body: "carry on"))

        #expect(try await store.setting(ConversationListing.onHoldKey(spoken.id)) == nil)
        #expect(try await store.setting(ConversationListing.onHoldKey(other.id)) == "1")
    }
}
