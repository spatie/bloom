import Foundation
import Testing
@testable import BloomCore

/// Where the lists without project headers draw a separator.
@Suite("Project runs")
struct ProjectRunsTests {
    private let bloom = RepoID("bloom")
    private let api = RepoID("api")

    private func separators(above owners: [RepoID?]) -> [ProjectRuns.Separator?] {
        ProjectRuns.placements(above: owners).map { $0?.separator }
    }

    @Test func anEmptyListDrawsNothing() {
        #expect(ProjectRuns.placements(above: []).isEmpty)
    }

    @Test func aRunIsNamedOnceAboveItsFirstRow() {
        #expect(separators(above: [bloom, bloom, bloom, api]) == [.project(bloom), nil, nil, .project(api)])
    }

    @Test func oneProjectIsNamedToo() {
        #expect(separators(above: [bloom, bloom]) == [.project(bloom), nil])
    }

    @Test func alternatingProjectsAreEachNamed() {
        #expect(separators(above: [bloom, api, bloom]) == [.project(bloom), .project(api), .project(bloom)])
    }

    @Test func twoRunsOfOneProjectAreToldApart() {
        let placements = ProjectRuns.placements(above: [bloom, api, bloom]).compactMap { $0 }
        #expect(placements.map(\.occurrence) == [0, 0, 1])
        #expect(Set(placements).count == placements.count)
    }

    @Test func aConversationAfterAProjectIsNotLeftUnderItsName() {
        #expect(separators(above: [bloom, nil, nil, bloom])
            == [.project(bloom), .conversations, nil, .project(bloom)])
    }

    @Test func conversationsAtTheTopNeedNoSeparator() {
        #expect(separators(above: [nil, nil, bloom]) == [nil, nil, .project(bloom)])
    }
}
