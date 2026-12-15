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

    @Test func onlyTheStatusViewOfSeveralProjectsNamesItsRows() {
        #expect(StatusProjectLabelling.perRow.namesProjectOnRow(inStatusView: true))
        #expect(!StatusProjectLabelling.perRow.namesProjectOnRow(inStatusView: false))
        #expect(!StatusProjectLabelling.scope(bloom).namesProjectOnRow(inStatusView: true))
        #expect(!StatusProjectLabelling.none.namesProjectOnRow(inStatusView: true))
    }
}
