import Foundation

/// Where the sidebar draws a separator naming a project, in the lists that have no project headers.
///
/// The status view and On hold both mix the rows of every project, so neither has a header that
/// says where the work lives. A separator stands above each run of one project's rows instead: a
/// project that dominates a list is named once, and projects that alternate are each named.
///
/// It is a row of its own rather than a label on the first workspace of the run, because a label
/// inside that row was selected with it and read as part of one workspace's name.
public enum ProjectRuns {
    public enum Separator: Hashable, Sendable {
        case project(RepoID)
        /// On hold lists conversations among the workspaces, and they belong to no project.
        case conversations
    }

    /// A separator and how many like it the list has already drawn, which is what tells two runs of
    /// one project apart while staying the same when the rows inside a run change.
    public struct Placement: Hashable, Sendable {
        public let separator: Separator
        public let occurrence: Int

        public var id: String {
            switch separator {
            case .project(let repoID): "project:\(repoID.rawValue):\(occurrence)"
            case .conversations: "conversations:\(occurrence)"
            }
        }
    }

    /// What to draw above each row, nil where the row carries on the run above it.
    ///
    /// Conversations are only separated from a project that comes before them. Left alone under its
    /// separator they would read as that project's, and at the top of the list there is nothing to
    /// tell them apart from.
    ///
    /// - Parameter owners: the project of each row in the order they are drawn, nil for a
    ///   conversation. One section at a time, so that every section names its own first project.
    public static func placements(above owners: [RepoID?]) -> [Placement?] {
        var drawn: [Separator: Int] = [:]
        return owners.indices.map { offset in
            let isFirst = offset == owners.startIndex
            guard isFirst || owners[offset] != owners[offset - 1] else { return nil }
            guard let separator = owners[offset].map(Separator.project) ?? (isFirst ? nil : .conversations) else {
                return nil
            }
            defer { drawn[separator, default: 0] += 1 }
            return Placement(separator: separator, occurrence: drawn[separator, default: 0])
        }
    }
}
