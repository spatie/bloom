import Foundation
import Testing
@testable import BloomCore

/// How a section of the status view is gathered by project.
@Suite("Project groups")
struct ProjectGroupTests {
    private struct Row {
        var name: String
        var project: RepoID
    }

    private let bloom = RepoID("bloom")
    private let api = RepoID("api")

    private func groups(_ rows: [Row]) -> [ProjectGroup<Row>] {
        ProjectGroup.grouping(rows, by: \.project)
    }

    @Test func anEmptyListHasNoGroups() {
        #expect(groups([]).isEmpty)
    }

    @Test func aProjectThatComesBackIsOneGroup() {
        let grouped = groups([
            Row(name: "a1", project: bloom), Row(name: "b1", project: api),
            Row(name: "a2", project: bloom), Row(name: "b2", project: api),
        ])
        #expect(grouped.map(\.project) == [bloom, api])
        #expect(grouped.map { $0.items.map(\.name) } == [["a1", "a2"], ["b1", "b2"]])
    }

    @Test func theProjectOfTheFirstRowLeads() {
        #expect(groups([Row(name: "b", project: api), Row(name: "a", project: bloom)]).map(\.project) == [api, bloom])
    }
}
