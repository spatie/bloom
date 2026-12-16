import Foundation

/// One project's rows, in a sidebar list that mixes projects and has no header to say which is
/// which: the status view's sections, and On hold.
///
/// The list is sorted first and grouped second, so the project of the row that sorts first leads,
/// and each project's rows keep their order. Left ungrouped, a section sorted by recency named the
/// same project again every time work had moved between two of them.
public struct ProjectGroup<Item> {
    /// Nil for conversations, which On hold lists among the workspaces and which have no project.
    public let project: RepoID?
    public private(set) var items: [Item]

    /// - Parameter items: one section's rows, already sorted.
    public static func grouping(_ items: [Item], by project: (Item) -> RepoID?) -> [ProjectGroup] {
        var groups: [ProjectGroup] = []
        var positions: [RepoID?: Int] = [:]
        for item in items {
            let owner = project(item)
            if let position = positions[owner] {
                groups[position].items.append(item)
            } else {
                positions[owner] = groups.count
                groups.append(ProjectGroup(project: owner, items: [item]))
            }
        }
        return groups
    }
}
