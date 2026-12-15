import Foundation

/// How the status view says which project each workspace belongs to.
///
/// In that view the rows of every project are interleaved by what each agent is doing, so no
/// header above a row says where the work lives. What answers it depends on how many projects the
/// pane is drawing, and that is the decision this type holds, here rather than in the view so a
/// suite can pin it:
///
/// * **Several projects** name themselves on every row, above the workspace's own name. Putting the
///   name in a section heading instead does not hold, because two projects share a status as soon
///   as there are two projects.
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
    /// More than one project is in the list, so each row names its own.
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

    /// Whether a row has to carry its project's name itself, because no header or line above it
    /// says which project it is: only in the status view, and only when it is drawing several
    /// projects. A worktree still being cut asks the same question as a stored row, so the two
    /// agree and one can replace the other without changing height.
    public func namesProjectOnRow(inStatusView: Bool) -> Bool {
        inStatusView && self == .perRow
    }
}
