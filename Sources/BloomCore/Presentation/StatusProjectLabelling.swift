import Foundation

/// How the status view says which project each workspace belongs to.
///
/// In that view the rows of every project are interleaved by what each agent is doing, so no
/// header above a row says where the work lives. What answers it depends on how many projects the
/// pane is drawing, and that is the decision this type holds, here rather than in the view so a
/// suite can pin it:
///
/// * **Several projects** name themselves above the workspace's own name, on the first row of each
///   run of one project's rows. Putting the name in a section heading instead does not hold,
///   because two projects share a status as soon as there are two projects.
/// * **One project** says it once, on a line above the sections. A name on every row would repeat
///   one word down the whole pane, and saying nothing leaves the reader with no idea whose list it
///   is, which is what happens in the project view too once it is scrolled.
/// * **No project** has nothing to say.
///
/// A project counts whatever the pane holds: a section folded away still has its rows, and a
/// worktree still being cut belongs to a project even though it has no `Workspace` to sort yet.
public enum StatusProjectLabelling: Equatable, Sendable {
    case none
    /// Every row is from this one project, so it is named once, above the list.
    case scope(RepoID)
    /// More than one project is in the list, so its rows name their projects. See `namedRows`.
    case perRow

    public static func of(listing: SidebarStatusListing, pending: [PendingWorkspace]) -> Self {
        of(listing.sections.flatMap(\.workspaces).map(\.repoID) + pending.map(\.repoID))
    }

    public static func of(_ projects: some Sequence<RepoID>) -> Self {
        var only: RepoID?
        for project in projects {
            if let seen = only, seen != project { return .perRow }
            only = project
        }
        return only.map(Self.scope) ?? .none
    }

    /// Which rows say their project, in the status view of several projects: the first of each
    /// run of one project's rows within a section, and none of the others.
    ///
    /// A run is a stretch of consecutive rows from the same project in one section. Naming every
    /// row repeated one word down the pane when a project dominates, and the rows under a named
    /// one read as its own, the way the rows under a project's header do. When projects alternate
    /// every row starts a run, so every row is named and nothing is lost. The count resets at each
    /// section heading, so a row never leans on a name that sits in another section.
    ///
    /// A worktree still being cut takes its place after the section's stored rows, the order
    /// `SidebarStatusRows` draws it in. Where the stored row lands in the same place the swap
    /// changes nothing. A new row takes the end of its own project's block, so it can also land
    /// elsewhere, and then it moves and its name may come or go with it.
    ///
    /// Empty unless the pane holds several projects: one is named once above the list, and none
    /// has nothing to say.
    public static func namedRows(
        in listing: SidebarStatusListing, pending: [PendingWorkspace]
    ) -> Set<WorkspaceID> {
        guard of(listing: listing, pending: pending) == .perRow else { return [] }

        var named = Set<WorkspaceID>()
        var sections = listing.sections.map { ($0.group, $0.workspaces.map { ($0.id, $0.repoID) }) }
        let waiting = pending.map { ($0.id, $0.repoID) }
        if let working = sections.firstIndex(where: { $0.0 == .working }) {
            sections[working].1 += waiting
        } else if !waiting.isEmpty {
            sections.append((.working, waiting))
        }

        for (_, rows) in sections {
            for (index, isStart) in runStarts(rows.map(\.1)).enumerated() where isStart {
                named.insert(rows[index].0)
            }
        }
        return named
    }

    /// For each project in a section's order, whether it begins a run: the first, and every one
    /// that differs from the one before it.
    public static func runStarts(_ projects: [RepoID]) -> [Bool] {
        projects.indices.map { $0 == 0 || projects[$0] != projects[$0 - 1] }
    }
}
