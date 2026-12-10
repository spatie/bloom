import Foundation

/// Saved presentation choices for a conversation with no project.
public enum ConversationListing {
    public static func pinnedKey(_ id: SessionID) -> String {
        "conversation.pinned.\(id.rawValue)"
    }

    public static func colourKey(_ id: SessionID) -> String {
        "conversation.colour.\(id.rawValue)"
    }

    public static let onHoldPrefix = "conversation.onHold."

    /// Set aside like a workspace on hold, and cleared the same way: by any message sent to it,
    /// in `Store.enqueueDelivery`.
    public static func onHoldKey(_ id: SessionID) -> String {
        onHoldPrefix + id.rawValue
    }

    /// What the hold setting stores: when it went on. `"1"`, written before holds were dated,
    /// reads as the distant past, so those sort after every dated hold.
    public static func onHoldValue(_ date: Date) -> String {
        String(date.timeIntervalSince1970)
    }

    public static func heldAt(stored: String) -> Date? {
        if stored == "1" { return .distantPast }
        return Double(stored).map(Date.init(timeIntervalSince1970:))
    }

    /// The rail's two runs: what is under Conversations, and what waits under On hold.
    ///
    /// A conversation with an open turn stays with the others even while its mark is still
    /// stored: a permission question asked under a folded On hold would wait there unseen. That
    /// is the window a message sent through the bridge leaves until its turn ends.
    public static func split(
        _ sessions: [Session], pinned: Set<SessionID>, onHold: Set<SessionID>, active: Set<SessionID>
    ) -> (listed: [Session], onHold: [Session]) {
        let held = onHold.subtracting(active)
        let all = ordered(sessions, pinned: pinned)
        return (all.filter { !held.contains($0.id) }, all.filter { held.contains($0.id) })
    }

    /// A pin changes the group. Within each group, creation order stays stable while a turn runs.
    public static func ordered(_ sessions: [Session], pinned: Set<SessionID>) -> [Session] {
        sessions.sorted { left, right in
            let leftPinned = pinned.contains(left.id)
            let rightPinned = pinned.contains(right.id)
            if leftPinned != rightPinned { return leftPinned }
            if left.sortOrder != right.sortOrder { return left.sortOrder > right.sortOrder }
            return left.id.rawValue < right.id.rawValue
        }
    }

    /// Applies a sidebar drag while keeping pinned and unpinned rows in their own runs.
    public static func reordered(
        _ sessions: [Session], pinned: Set<SessionID>, from offsets: IndexSet, to destination: Int
    ) -> [Session]? {
        guard !offsets.isEmpty, offsets.allSatisfy(sessions.indices.contains),
              (0...sessions.count).contains(destination) else { return nil }
        let moving = offsets.map { sessions[$0] }
        var remaining = sessions.enumerated().compactMap { offset, session in
            offsets.contains(offset) ? nil : session
        }
        let adjusted = destination - offsets.filter { $0 < destination }.count
        remaining.insert(contentsOf: moving, at: adjusted)
        let oldPins = sessions.map { pinned.contains($0.id) }
        let newPins = remaining.map { pinned.contains($0.id) }
        return oldPins == newPins ? remaining : nil
    }

    public static func status(
        isRunning: Bool, isAwaitingPermission: Bool, isUnread: Bool
    ) -> WorkspaceStatus {
        if isAwaitingPermission { return .awaitingPermission }
        if isRunning { return .running }
        if isUnread { return .unread }
        return .clean
    }
}
