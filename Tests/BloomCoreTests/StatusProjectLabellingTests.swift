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

    @Test func onlyTheStatusViewOfSeveralProjectsNamesItsRows() {
        #expect(StatusProjectLabelling.perRow.namesProjectOnRow(inStatusView: true))
        #expect(!StatusProjectLabelling.perRow.namesProjectOnRow(inStatusView: false))
        #expect(!StatusProjectLabelling.scope(bloom).namesProjectOnRow(inStatusView: true))
        #expect(!StatusProjectLabelling.none.namesProjectOnRow(inStatusView: true))
    }
}
