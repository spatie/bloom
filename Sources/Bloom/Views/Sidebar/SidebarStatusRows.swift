import BloomCore

/// The run of rows the pane draws when it is grouped by status rather than by project.
///
/// The sections and which workspace is in which are `SidebarStatusListing`'s, in the core, where
/// they are tested. What is here is only the flattening into rows, which is the same shape
/// `SidebarPaneRow.rows` produces for the project view so that one `ForEach`, one selection and one
/// set of animations serve both.
///
/// There are no project headers in this shape, so each section gathers its rows by project under a
/// separator that names it. See `ProjectGroup`.
enum SidebarStatusRows {
    /// - Parameter folded: the sections the owner has folded away. Only `idle` can be one, and it
    ///   still draws its heading and its count, so a folded section is never a section that has
    ///   quietly disappeared.
    /// - Parameter pending: the workspaces being cut right now, which belong under Working: a
    ///   worktree being made is the one thing happening that has no workspace row yet.
    static func rows(
        listing: SidebarStatusListing,
        projectName: (RepoID) -> String,
        folded: Set<SidebarStatusGroup>,
        crew: (WorkspaceID) -> [CrewRow] = { _ in [] },
        subagents: (WorkspaceID) -> [SubagentRow] = { _ in [] },
        pending: [PendingWorkspace] = [],
        showsSubagents: (WorkspaceID) -> Bool = { _ in true }
    ) -> [SidebarPaneRow] {
        var rows: [SidebarPaneRow] = []
        var sections = listing.sections

        // A create that has not landed yet has no `Workspace` to sort, so it is put in the section
        // it will join the moment it does. Building the section when there is none is deliberate:
        // the pane must not go quiet between asking for a workspace and the row arriving.
        if !pending.isEmpty, !sections.contains(where: { $0.group == .working }) {
            let insertion = sections.firstIndex { $0.group == .idle } ?? sections.count
            sections.insert(.init(group: .working, workspaces: []), at: insertion)
        }

        for section in sections {
            let waiting = section.group == .working ? pending : []
            let isFolded = folded.contains(section.group)
            rows.append(.statusHeading(
                section.group,
                count: section.workspaces.count + waiting.count,
                isFolded: isFolded
            ))
            guard !isFolded else { continue }

            let entries = section.workspaces.map(Entry.workspace) + waiting.map(Entry.pending)
            for project in ProjectGroup.grouping(entries, by: \.repoID) {
                guard let repoID = project.project else { continue }
                let title = projectName(repoID)
                rows.append(.projectSeparator(repoID, title: title, section: section.group))
                for entry in project.items {
                    switch entry {
                    case .pending(let pending):
                        rows.append(.pending(pending))
                    case .workspace(let workspace):
                        rows.append(.workspace(workspace, projectName: title))
                        rows.append(contentsOf: crew(workspace.id).map {
                            .crew($0, workspaceID: workspace.id, repoID: repoID)
                        })
                        guard showsSubagents(workspace.id) else { continue }
                        rows.append(contentsOf: subagents(workspace.id).map {
                            .subagent($0, workspaceID: workspace.id, repoID: repoID)
                        })
                    }
                }
            }
        }

        return rows
    }

    private enum Entry {
        case workspace(Workspace)
        case pending(PendingWorkspace)

        var repoID: RepoID? {
            switch self {
            case .workspace(let workspace): workspace.repoID
            case .pending(let pending): pending.repoID
            }
        }
    }
}
