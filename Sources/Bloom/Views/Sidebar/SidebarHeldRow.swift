import BloomCore
import Foundation

/// One row of the On hold section, where workspaces and conversations are a single list ordered by
/// `OnHoldOrder`, then gathered by project.
struct SidebarHeldRow: Identifiable {
    enum Kind {
        case workspace(Workspace, projectName: String)
        case conversation(Session)
        case separator(RepoID?, title: String)
    }

    let kind: Kind
    let name: String
    let heldAt: Date?

    var id: String {
        switch kind {
        case .workspace(let workspace, _): "workspace:\(workspace.id.rawValue)"
        case .conversation(let chat): "conversation:\(chat.id.rawValue)"
        case .separator(let project, _): "separator:\(project?.rawValue ?? "")"
        }
    }

    /// The rows gathered by project, each under a separator. Conversations alone need none: there is
    /// nothing to tell them apart from.
    static func separated(_ rows: [SidebarHeldRow]) -> [SidebarHeldRow] {
        let groups = ProjectGroup.grouping(rows, by: \.owner)
        guard groups.contains(where: { $0.project != nil }) else { return rows }
        return groups.flatMap { group in
            let title = group.items.first?.projectName ?? "Conversations"
            return [SidebarHeldRow(kind: .separator(group.project, title: title), name: title, heldAt: nil)] + group.items
        }
    }

    private var owner: RepoID? {
        guard case .workspace(let workspace, _) = kind else { return nil }
        return workspace.repoID
    }

    private var projectName: String? {
        guard case .workspace(_, let projectName) = kind else { return nil }
        return projectName
    }
}
