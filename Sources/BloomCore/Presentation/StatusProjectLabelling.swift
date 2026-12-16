import Foundation

/// How the status view says which project each workspace belongs to.
///
/// In that view the rows of every project are interleaved by what each agent is doing, so no
/// header above a row says where the work lives. The answer is one rule, here rather than in the
/// view so a suite can pin it: the first row of each run of one project's rows, within a section,
/// names its project above the workspace's own name, and the rows under it read as its own, the
/// way the rows under a project's header do.
///
/// * A project that dominates a section is named once rather than on every row.
/// * Projects that alternate each start a run, so every row is named and nothing is lost.
/// * One project is the same rule: it is named on the first row of each section. It needs no line
///   of its own above the list, and a second project turning up changes nothing about the others.
///
/// Putting the name in a section heading instead does not hold, because two projects share a
/// status as soon as there are two projects.
public enum StatusProjectLabelling {
    /// Which rows say their project: the first of each run of one project's rows within a section.
    ///
    /// The count resets at each section heading, so a row never leans on a name that sits in
    /// another section.
    ///
    /// A worktree still being cut takes its place after the section's stored rows, the order
    /// `SidebarStatusRows` draws it in. Where the stored row lands in the same place the swap
    /// changes nothing. A new row takes the end of its own project's block, so it can also land
    /// elsewhere, and then it moves and its name may come or go with it.
    public static func namedRows(
        in listing: SidebarStatusListing, pending: [PendingWorkspace]
    ) -> Set<WorkspaceID> {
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
