import Foundation
import Testing
@testable import BloomCore

/// Which rows of the status view name their project: the first of each run within a section.
@Suite("Status view project labelling")
struct StatusProjectLabellingTests {
    private let bloom = RepoID("bloom")
    private let api = RepoID("api")

    private func workspace(_ id: String, in repo: RepoID) -> Workspace {
        Workspace(
            id: WorkspaceID(id), repoID: repo, name: id, branch: "bloom/\(id)",
            path: "/tmp/\(id)", baseBranch: "main"
        )
    }

    @Test func aRunNamesItsFirstRowOnly() {
        #expect(StatusProjectLabelling.runStarts([bloom, bloom, bloom, api, api, bloom])
            == [true, false, false, true, false, true])
        #expect(StatusProjectLabelling.runStarts([]) == [])
    }

    @Test func alternatingProjectsNameEveryRow() {
        #expect(StatusProjectLabelling.runStarts([bloom, api, bloom, api]) == [true, true, true, true])
    }

    @Test func anEmptyPaneNamesNothing() {
        #expect(StatusProjectLabelling.namedRows(in: .empty, pending: []).isEmpty)
    }

    @Test func aDominantProjectIsNamedOncePerSection() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .needsYou, workspaces: [workspace("a", in: bloom), workspace("b", in: bloom)]),
            .init(group: .idle, workspaces: [
                workspace("c", in: bloom), workspace("d", in: bloom), workspace("e", in: api),
            ]),
        ])
        // The idle section starts again at c, because the section above is not a name to lean on.
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [])
            == [WorkspaceID("a"), WorkspaceID("c"), WorkspaceID("e")])
    }

    @Test func oneProjectIsNamedOnTheFirstRowOfEachSection() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .needsYou, workspaces: [workspace("a", in: bloom), workspace("b", in: bloom)]),
            .init(group: .idle, workspaces: [workspace("c", in: bloom), workspace("d", in: bloom)]),
        ])
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [])
            == [WorkspaceID("a"), WorkspaceID("c")])
    }

    @Test func aWorktreeBeingCutFollowsTheStoredRowsOfWorking() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .working, workspaces: [workspace("a", in: bloom)]),
        ])
        let sameProject = PendingWorkspace(id: WorkspaceID("p1"), repoID: bloom, name: "p1")
        let otherProject = PendingWorkspace(id: WorkspaceID("p2"), repoID: api, name: "p2")
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [otherProject])
            == [WorkspaceID("a"), WorkspaceID("p2")])
        // The same project as the row above it continues that run.
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [sameProject])
            == [WorkspaceID("a")])
    }

    @Test func aWorktreeBeingCutWithNoWorkingSectionDoesNotJoinIdle() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .idle, workspaces: [workspace("x", in: bloom), workspace("y", in: api)]),
        ])
        // In Idle it would follow y and, being api, be a continuation. In its own Working section
        // it opens a run.
        let cutting = PendingWorkspace(id: WorkspaceID("p"), repoID: api, name: "p")
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [cutting])
            == [WorkspaceID("x"), WorkspaceID("y"), WorkspaceID("p")])
    }

    @Test func aWorktreeBeingCutIsNamedOnlyWhenItOpensARunAtTheEndOfWorking() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .working, workspaces: [workspace("a", in: bloom)]),
            .init(group: .idle, workspaces: [workspace("x", in: api)]),
        ])
        let cuttingHere = PendingWorkspace(id: WorkspaceID("p"), repoID: bloom, name: "p")
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [cuttingHere])
            == [WorkspaceID("a"), WorkspaceID("x")])
    }
}
