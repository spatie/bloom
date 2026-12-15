import Foundation
import Testing
@testable import BloomCore

/// How the status view says which project a row belongs to, by how many projects it is drawing.
@Suite("Status view project labelling")
struct StatusProjectLabellingTests {
    private let bloom = RepoID("bloom")
    private let api = RepoID("api")

    @Test func anEmptyPaneHasNothingToName() {
        #expect(StatusProjectLabelling.of([RepoID]()) == .none)
    }

    @Test func oneProjectIsNamedOnceHoweverManyRowsItHas() {
        #expect(StatusProjectLabelling.of([bloom, bloom, bloom]) == .scope(bloom))
    }

    @Test func twoProjectsEachNameTheirOwnRows() {
        #expect(StatusProjectLabelling.of([bloom, api]) == .perRow)
    }

    @Test func aSecondProjectLateInTheListStillCounts() {
        #expect(StatusProjectLabelling.of([bloom, bloom, bloom, api]) == .perRow)
    }

    private func workspace(_ id: String, in repo: RepoID) -> Workspace {
        Workspace(
            id: WorkspaceID(id), repoID: repo, name: id, branch: "bloom/\(id)",
            path: "/tmp/\(id)", baseBranch: "main"
        )
    }

    @Test func aWorktreeBeingCutInAnotherProjectMakesTheListPerRow() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .idle, workspaces: [workspace("one", in: bloom)]),
        ])
        #expect(StatusProjectLabelling.of(listing: listing, pending: []) == .scope(bloom))

        let cutting = PendingWorkspace(id: WorkspaceID("new"), repoID: api, name: "new")
        #expect(StatusProjectLabelling.of(listing: listing, pending: [cutting]) == .perRow)
    }

    @Test func everySectionCountsIncludingOneTheOwnerHasFolded() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .needsYou, workspaces: [workspace("one", in: bloom)]),
            .init(group: .idle, workspaces: [workspace("two", in: api)]),
        ])
        #expect(StatusProjectLabelling.of(listing: listing, pending: []) == .perRow)
    }

    @Test func aRunNamesItsFirstRowOnly() {
        #expect(StatusProjectLabelling.runStarts([bloom, bloom, bloom, api, api, bloom])
            == [true, false, false, true, false, true])
        #expect(StatusProjectLabelling.runStarts([]) == [])
    }

    @Test func alternatingProjectsNameEveryRow() {
        #expect(StatusProjectLabelling.runStarts([bloom, api, bloom, api]) == [true, true, true, true])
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

    @Test func onlyAListOfSeveralProjectsNamesAnyRow() {
        let one = SidebarStatusListing(sections: [
            .init(group: .idle, workspaces: [workspace("a", in: bloom), workspace("b", in: bloom)]),
        ])
        #expect(StatusProjectLabelling.namedRows(in: one, pending: []).isEmpty)
        #expect(StatusProjectLabelling.namedRows(in: .empty, pending: []).isEmpty)
    }

    @Test func aWorktreeBeingCutFollowsTheStoredRowsOfWorking() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .working, workspaces: [workspace("a", in: bloom)]),
        ])
        let sameProject = PendingWorkspace(id: WorkspaceID("p1"), repoID: bloom, name: "p1")
        let otherProject = PendingWorkspace(id: WorkspaceID("p2"), repoID: api, name: "p2")
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [otherProject])
            == [WorkspaceID("a"), WorkspaceID("p2")])
        // Same project as the row above it, in a pane that holds only that project: nothing named.
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [sameProject]).isEmpty)
    }

    @Test func aWorktreeBeingCutGetsAWorkingSectionWhenThereIsNone() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .idle, workspaces: [workspace("a", in: bloom)]),
        ])
        let cutting = PendingWorkspace(id: WorkspaceID("p"), repoID: api, name: "p")
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [cutting])
            == [WorkspaceID("a"), WorkspaceID("p")])
    }

    @Test func aWorktreeBeingCutIsNamedOnlyWhenItOpensARunAtTheEndOfWorking() {
        let listing = SidebarStatusListing(sections: [
            .init(group: .working, workspaces: [workspace("a", in: bloom)]),
            .init(group: .idle, workspaces: [workspace("x", in: api)]),
        ])
        // Same project as the last row of Working, in a pane that holds two: it follows that row.
        let cuttingHere = PendingWorkspace(id: WorkspaceID("p"), repoID: bloom, name: "p")
        #expect(StatusProjectLabelling.namedRows(in: listing, pending: [cuttingHere])
            == [WorkspaceID("a"), WorkspaceID("x")])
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
}
