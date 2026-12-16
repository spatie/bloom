import BloomCore
import Foundation

/// One row of the On hold section, where workspaces and conversations are a single list ordered by
/// `OnHoldOrder`.
struct SidebarHeldRow: Identifiable {
    enum Kind {
        case workspace(Workspace, projectName: String)
        case conversation(Session)
        case separator(ProjectRuns.Placement, title: String)
    }

    let kind: Kind
    let name: String
    let heldAt: Date?

    var id: String {
        switch kind {
        case .workspace(let workspace, _): "workspace:\(workspace.id.rawValue)"
        case .conversation(let chat): "conversation:\(chat.id.rawValue)"
        case .separator(let placement, _): "run:\(placement.id)"
        }
    }

    /// The rows with a separator above each run of one project's. See `ProjectRuns`.
    static func separated(_ rows: [SidebarHeldRow]) -> [SidebarHeldRow] {
        let placements = ProjectRuns.placements(above: rows.map(\.owner))
        return zip(rows, placements).flatMap { row, placement in
            guard let placement else { return [row] }
            let title = row.projectName ?? "Conversations"
            return [SidebarHeldRow(kind: .separator(placement, title: title), name: title, heldAt: nil), row]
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
