import Foundation
import Testing
@testable import BloomCore

/// Where the status view draws a separator naming a project.
@Suite("Project runs")
struct ProjectRunsTests {
    private let bloom = RepoID("bloom")
    private let api = RepoID("api")

    private func named(above projects: [RepoID]) -> [RepoID?] {
        ProjectRuns.placements(above: projects).map { $0?.repoID }
    }

    @Test func anEmptyListDrawsNothing() {
        #expect(ProjectRuns.placements(above: []).isEmpty)
    }

    @Test func aRunIsNamedOnceAboveItsFirstRow() {
        #expect(named(above: [bloom, bloom, bloom, api]) == [bloom, nil, nil, api])
    }

    @Test func oneProjectIsNamedToo() {
        #expect(named(above: [bloom, bloom]) == [bloom, nil])
    }

    @Test func alternatingProjectsAreEachNamed() {
        #expect(named(above: [bloom, api, bloom]) == [bloom, api, bloom])
    }

    @Test func twoRunsOfOneProjectAreToldApart() {
        let placements = ProjectRuns.placements(above: [bloom, api, bloom]).compactMap { $0 }
        #expect(placements.map(\.occurrence) == [0, 0, 1])
        #expect(Set(placements).count == placements.count)
    }
}
