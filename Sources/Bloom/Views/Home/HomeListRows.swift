import SwiftUI
import BloomCore

/// Everything Home's row builders read besides the rows themselves.
struct HomeListRowState: Equatable, Sendable {
    var isPresented: Bool
    var now: Date
    var renaming: WorkspaceID?
    var selected: WorkspaceID?
    var arriving: Set<WorkspaceID>
    var running: Set<WorkspaceID>
    var waiting: Set<WorkspaceID>
    var starting: WorkspaceStartHold
}

/// Home's dated rows behind an equality check. `HomeView`'s body runs on most writes to the app
/// model, Home hidden or not, and each run made the `List` diff every row on the main thread.
struct HomeListRows<WorkspaceRow: View, ConversationRow: View>: View, Equatable {
    let groups: [HomeMixedGroup]
    let state: HomeListRowState
    let rowInsets: EdgeInsets
    @ViewBuilder let workspaceRow: (HomeRow) -> WorkspaceRow
    @ViewBuilder let conversationRow: (Session) -> ConversationRow

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        HomeListRowsDiff.isUnchanged(
            wasPresented: lhs.state.isPresented, isPresented: rhs.state.isPresented
        ) {
            lhs.state == rhs.state && lhs.groups == rhs.groups
        }
    }

    var body: some View {
        ForEach(groups) { group in
            Section {
                HomeGroupHeading(title: group.title)
                    .listRowInsets(rowInsets)
                    .listRowBackground(Color.clear)
                    .selectionDisabled()

                ForEach(group.items) { item in
                    switch item.content {
                    case .workspace(let row): workspaceRow(row)
                    case .conversation(let conversation): conversationRow(conversation)
                    }
                }
            }
        }
    }
}
