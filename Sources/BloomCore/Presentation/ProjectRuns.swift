import Foundation

/// Where the status view draws a separator naming a project.
///
/// That view mixes the rows of every project, so it has no header that says where the work lives.
/// A separator stands above each run of one project's rows instead: a project that dominates a
/// section is named once, and projects that alternate are each named.
///
/// It is a row of its own rather than a label on the first workspace of the run, because a label
/// inside that row was selected with it and read as part of one workspace's name.
public enum ProjectRuns {
    /// The project to name and how many times the section has already named it, which is what tells
    /// two runs of one project apart while staying the same when the rows inside a run change.
    public struct Placement: Hashable, Sendable {
        public let repoID: RepoID
        public let occurrence: Int

        public var id: String { "\(repoID.rawValue):\(occurrence)" }
    }

    /// What to draw above each row, nil where the row carries on the run above it.
    ///
    /// - Parameter projects: the project of each row in the order they are drawn. One section at a
    ///   time, so that every section names its own first project.
    public static func placements(above projects: [RepoID]) -> [Placement?] {
        var drawn: [RepoID: Int] = [:]
        return projects.indices.map { offset in
            let project = projects[offset]
            guard offset == projects.startIndex || project != projects[offset - 1] else { return nil }
            defer { drawn[project, default: 0] += 1 }
            return Placement(repoID: project, occurrence: drawn[project, default: 0])
        }
    }
}
