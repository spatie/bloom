import Foundation
import Testing
@testable import BloomCore

/// The reference table: one row per link, a write that names only what it changes, and an agent
/// that cannot touch what the owner wrote.
@Suite("Workspace reference store", .tags(.persistence), .scratchDirectory)
struct WorkspaceReferenceStoreTests {
    private func seed(_ store: Store) async throws -> Workspace {
        let repo = try await store.upsert(Repo(name: "bloom", path: TestScratch.unique("repo")))
        return try await store.upsert(Workspace(
            repoID: repo.id, name: "refs", branch: "bloom/refs-\(UUID().uuidString)",
            path: TestScratch.unique("worktree"), baseBranch: "main"
        ))
    }

    private func added(_ result: ReferenceAddition) throws -> WorkspaceReference {
        switch result {
        case .added(let row), .unchanged(let row), .restored(let row): return row
        case .updated(_, let current): return current
        case .full: throw TestFailure("the workspace was full")
        }
    }

    /// The row a result carries, for the cases that carry one. Compared by id throughout this
    /// suite: a `Date` goes to SQLite as seconds and comes back through the same conversion, so a
    /// row read back is not always bit for bit the row that was written.
    private func row(of edit: ReferenceEdit) -> WorkspaceReference? {
        switch edit {
        case .edited(_, let current): current
        case .unchanged(let row), .refused(let row), .collides(let row): row
        case .notFound: nil
        }
    }

    @Test("round-trips a reference and keeps the order the band draws")
    func roundTrips() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        _ = try await store.addReference(
            .init(title: "Docs", url: "https://example.com/docs", detail: "read first"),
            workspaceID: workspace.id, by: .agent
        )
        _ = try await store.addReference(
            .init(kind: .task, title: "Task", url: "https://app.clickup.com/t/1"),
            workspaceID: workspace.id, by: .agent
        )

        let rows = try await store.references(workspaceID: workspace.id)
        #expect(rows.map(\.title) == ["Docs", "Task"])
        #expect(rows[0].kind == .other)
        #expect(rows[0].detail == "read first")
        #expect(rows[0].url == "https://example.com/docs")
        #expect(rows[0].source == .agent)
    }

    @Test("the same link added again writes over the named columns and keeps the rest")
    func addIsIdempotent() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        let first = try added(try await store.addReference(
            .init(kind: .mergeRequest, title: "MR", url: "https://git.example.com/p/-/merge_requests/9", detail: "draft"),
            workspaceID: workspace.id, by: .agent, at: Date(timeIntervalSince1970: 10)
        ))

        let again = try await store.addReference(
            .init(title: "MR: ready", url: "https://git.example.com/p/-/merge_requests/9/"),
            workspaceID: workspace.id, by: .agent, at: Date(timeIntervalSince1970: 20)
        )
        guard case let .updated(previous, current) = again else {
            Issue.record("expected an update, got \(again)")
            return
        }
        #expect(previous.title == "MR")
        #expect(current.id == first.id)
        #expect(current.title == "MR: ready")
        #expect(current.kind == .mergeRequest)
        #expect(current.detail == "draft")
        #expect(abs(current.createdAt.timeIntervalSince(first.createdAt)) < 0.001)
        #expect(try await store.references(workspaceID: workspace.id).count == 1)
    }

    @Test("an agent adding a link the owner wrote leaves it alone, and an owner edit claims a row")
    func ownersRowsAreTheirs() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        let mine = try added(try await store.addReference(
            .init(title: "Mine", url: "https://example.com/a"), workspaceID: workspace.id, by: .owner
        ))

        let agentTry = try await store.addReference(
            .init(title: "Overwritten", url: "https://example.com/a"), workspaceID: workspace.id, by: .agent
        )
        guard case .unchanged(let left) = agentTry else {
            Issue.record("expected the owner's row to be left alone, got \(agentTry)")
            return
        }
        #expect(left.id == mine.id)
        #expect(left.title == "Mine")
        #expect(left.source == .owner)

        let theirs = try added(try await store.addReference(
            .init(title: "Agent's", url: "https://example.com/b"), workspaceID: workspace.id, by: .agent
        ))
        let claimed = try await store.editReference(
            id: theirs.id, workspaceID: workspace.id, by: .owner, .init(title: "Corrected")
        )
        guard case let .edited(_, current) = claimed else {
            Issue.record("expected an edit, got \(claimed)")
            return
        }
        #expect(current.source == .owner)

        let refused = try await store.editReference(
            id: theirs.id, workspaceID: workspace.id, by: .agent, .init(title: "Again")
        )
        guard case .refused(let refusedRow) = refused else {
            Issue.record("expected a refusal, got \(refused)")
            return
        }
        #expect(refusedRow.id == theirs.id)
        let kept = try await store.removeReference(id: theirs.id, workspaceID: workspace.id, by: .agent)
        guard case .refused = kept else {
            Issue.record("expected a refusal, got \(kept)")
            return
        }
        #expect(try await store.references(workspaceID: workspace.id).count == 2)
    }

    @Test("an edit onto another row's link collides, and one that says nothing new is unchanged")
    func editCollisionAndNoop() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        let first = try added(try await store.addReference(
            .init(title: "A", url: "https://example.com/a"), workspaceID: workspace.id, by: .agent
        ))
        let second = try added(try await store.addReference(
            .init(title: "B", url: "https://example.com/b"), workspaceID: workspace.id, by: .agent
        ))

        let collision = try await store.editReference(
            id: second.id, workspaceID: workspace.id, by: .agent, .init(url: "https://example.com/a")
        )
        guard case .collides(let other) = collision else {
            Issue.record("expected a collision, got \(collision)")
            return
        }
        #expect(other.id == first.id)

        let noop = try await store.editReference(
            id: second.id, workspaceID: workspace.id, by: .agent, .init(title: "B")
        )
        guard case .unchanged(let same) = noop else {
            Issue.record("expected no change, got \(noop)")
            return
        }
        #expect(same.id == second.id)
    }

    @Test("an id from another workspace is not found, and cannot be removed")
    func scopedToTheWorkspace() async throws {
        let store = try makeTestStore("references")
        let home = try await seed(store)
        let elsewhere = try await seed(store)
        let row = try added(try await store.addReference(
            .init(title: "Private", url: "https://example.com/p"), workspaceID: home.id, by: .agent
        ))

        let edit = try await store.editReference(id: row.id, workspaceID: elsewhere.id, by: .agent, .init(title: "x"))
        #expect(self.row(of: edit) == nil)
        let removal = try await store.removeReference(id: row.id, workspaceID: elsewhere.id, by: .agent)
        guard case .notFound = removal else {
            Issue.record("expected not found, got \(removal)")
            return
        }
        #expect(try await store.references(workspaceID: home.id).count == 1)
    }

    @Test("remove answers with the whole row so it can be put back")
    func removeReturnsTheRow() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        let row = try added(try await store.addReference(
            .init(title: "Staging", url: "https://staging.example.com/"), workspaceID: workspace.id, by: .agent
        ))

        let removal = try await store.removeReference(id: row.id, workspaceID: workspace.id, by: .agent)
        guard case .removed(let gone) = removal else {
            Issue.record("expected a removal, got \(removal)")
            return
        }
        #expect(gone.id == row.id)
        #expect(gone.url == "https://staging.example.com/")
        #expect(gone.removal?.by == .agent)
        #expect(try await store.references(workspaceID: workspace.id).isEmpty)
    }

    @Test("a workspace keeps no more than its ceiling")
    func ceiling() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        for index in 0..<WorkspaceReference.maxPerWorkspace {
            _ = try await store.addReference(
                .init(title: "Link \(index)", url: "https://example.com/\(index)"),
                workspaceID: workspace.id, by: .agent
            )
        }
        let over = try await store.addReference(
            .init(title: "One too many", url: "https://example.com/over"), workspaceID: workspace.id, by: .agent
        )
        guard case .full = over else {
            Issue.record("expected the workspace to be full, got \(over)")
            return
        }
        #expect(try await store.references(workspaceID: workspace.id).count == WorkspaceReference.maxPerWorkspace)
    }

    // MARK: - Removal and restore

    @Test("a removed row is kept aside, and restoring it as the owner makes it theirs")
    func removeThenRestore() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        let row = try added(try await store.addReference(
            .init(title: "Recette", url: "https://recette.example.com/"), workspaceID: workspace.id, by: .agent
        ))

        _ = try await store.removeReference(id: row.id, workspaceID: workspace.id, by: .agent)
        #expect(try await store.references(workspaceID: workspace.id).isEmpty)
        let removed = try await store.removedReferences(workspaceID: workspace.id)
        #expect(removed.map(\.id) == [row.id])
        #expect(removed.first?.removal?.by == .agent)

        let restore = try await store.restoreReference(id: row.id, workspaceID: workspace.id, by: .owner)
        guard case .restored(let back) = restore else {
            Issue.record("expected a restore, got \(restore)")
            return
        }
        #expect(back.id == row.id)
        #expect(back.source == .owner)
        #expect(try await store.references(workspaceID: workspace.id).map(\.id) == [row.id])
        #expect(try await store.removedReferences(workspaceID: workspace.id).isEmpty)
    }

    @Test("adding a removed link brings the same row back")
    func readdRestores() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        let row = try added(try await store.addReference(
            .init(title: "Recette", url: "https://recette.example.com/"), workspaceID: workspace.id, by: .agent
        ))
        _ = try await store.removeReference(id: row.id, workspaceID: workspace.id, by: .agent)

        let again = try await store.addReference(
            .init(title: "Recette again", url: "https://recette.example.com"), workspaceID: workspace.id, by: .agent
        )
        guard case .restored(let back) = again else {
            Issue.record("expected a restore, got \(again)")
            return
        }
        #expect(back.id == row.id)
        #expect(back.title == "Recette again")
        #expect(back.removal == nil)
        #expect(try await store.references(workspaceID: workspace.id).count == 1)
    }

    @Test("removed rows do not count towards the ceiling")
    func removedRowsAreNotCounted() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        var first: WorkspaceReference?
        for index in 0..<WorkspaceReference.maxPerWorkspace {
            let row = try added(try await store.addReference(
                .init(title: "Link \(index)", url: "https://example.com/\(index)"),
                workspaceID: workspace.id, by: .agent
            ))
            if first == nil { first = row }
        }
        let firstID = try #require(first?.id)
        _ = try await store.removeReference(id: firstID, workspaceID: workspace.id, by: .agent)

        let next = try await store.addReference(
            .init(title: "One more", url: "https://example.com/more"), workspaceID: workspace.id, by: .agent
        )
        guard case .added = next else {
            Issue.record("expected an add, got \(next)")
            return
        }
    }

    @Test("only the most recently removed rows are kept")
    func prunesOldRemovals() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        let total = WorkspaceReference.maxRemovedPerWorkspace + 1
        var ids: [WorkspaceReferenceID] = []
        for index in 0..<total {
            let row = try added(try await store.addReference(
                .init(title: "Old \(index)", url: "https://example.com/old/\(index)"),
                workspaceID: workspace.id, by: .agent
            ))
            ids.append(row.id)
        }
        for (index, id) in ids.enumerated() {
            _ = try await store.removeReference(
                id: id, workspaceID: workspace.id, by: .agent, at: Date(timeIntervalSince1970: Double(index + 1))
            )
        }

        let kept = try await store.removedReferences(workspaceID: workspace.id)
        #expect(kept.count == WorkspaceReference.maxRemovedPerWorkspace)
        #expect(!kept.map(\.id).contains(ids[0]))
        #expect(kept.first?.id == ids[total - 1])
    }

    @Test("editing onto a removed row's link wins over the removed row")
    func editOverRemovedLink() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        let gone = try added(try await store.addReference(
            .init(title: "Gone", url: "https://example.com/a"), workspaceID: workspace.id, by: .agent
        ))
        _ = try await store.removeReference(id: gone.id, workspaceID: workspace.id, by: .agent)
        let live = try added(try await store.addReference(
            .init(title: "Live", url: "https://example.com/b"), workspaceID: workspace.id, by: .agent
        ))

        let edit = try await store.editReference(
            id: live.id, workspaceID: workspace.id, by: .agent, .init(url: "https://example.com/a")
        )
        guard case .edited(_, let current) = edit else {
            Issue.record("expected an edit, got \(edit)")
            return
        }
        #expect(current.url == "https://example.com/a")
        #expect(try await store.removedReferences(workspaceID: workspace.id).isEmpty)
    }

    // MARK: - Order

    @Test("new rows go last, and a reorder writes the owner's order")
    func reorders() async throws {
        let store = try makeTestStore("references")
        let workspace = try await seed(store)
        var ids: [WorkspaceReferenceID] = []
        for (kind, title) in [(WorkspaceReference.Kind.doc, "Doc"), (.task, "Task"), (.environment, "Staging")] {
            ids.append(try added(try await store.addReference(
                .init(kind: kind, title: title, url: "https://example.com/\(title)"),
                workspaceID: workspace.id, by: .agent
            )).id)
        }
        #expect(try await store.references(workspaceID: workspace.id).map(\.title) == ["Doc", "Task", "Staging"])

        try await store.reorderReferences(workspaceID: workspace.id, ids: [ids[2], ids[0], ids[1]])
        #expect(try await store.references(workspaceID: workspace.id).map(\.title) == ["Staging", "Doc", "Task"])
    }

    @Test("a reorder names another workspace's ids to no effect")
    func reorderIsScoped() async throws {
        let store = try makeTestStore("references")
        let home = try await seed(store)
        let elsewhere = try await seed(store)
        let first = try added(try await store.addReference(
            .init(title: "First", url: "https://example.com/1"), workspaceID: home.id, by: .agent
        ))
        let second = try added(try await store.addReference(
            .init(title: "Second", url: "https://example.com/2"), workspaceID: home.id, by: .agent
        ))

        try await store.reorderReferences(workspaceID: elsewhere.id, ids: [second.id, first.id])
        #expect(try await store.references(workspaceID: home.id).map(\.title) == ["First", "Second"])
    }

    @Test("the table maps to its own observation domain")
    func domainMapsToTable() {
        #expect(StoreDomain(rawValue: "workspace_references") == .workspaceReferences)
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
