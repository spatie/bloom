import BloomCore
import Foundation

/// One row of the On hold section, where workspaces and conversations are a single list ordered by
/// `OnHoldOrder`.
struct SidebarHeldRow: Identifiable {
    enum Kind {
        case workspace(Workspace, projectName: String)
        case conversation(Session)
    }

    let kind: Kind
    let name: String
    let heldAt: Date?

    var id: String {
        switch kind {
        case .workspace(let workspace, _): "workspace:\(workspace.id.rawValue)"
        case .conversation(let chat): "conversation:\(chat.id.rawValue)"
        }
    }
}
