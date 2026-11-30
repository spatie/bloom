import Foundation
import BloomCore

/// Picking up, at launch, the chats that were waiting on the allowance when Bloom last quit. What
/// is saved and whether it still applies is `SavedLimitResume`; this finds the chat and arms it.
extension AppModel {
    /// Serialised across transcript instances, so closing and reopening a chat cannot let an old
    /// save overtake its cancellation, or an old cancellation erase a new wait.
    @discardableResult
    func saveLimitResume(_ saved: SavedLimitResume?, for sessionID: SessionID) -> Task<Void, Never> {
        changedLimitResumes.insert(sessionID)
        let previous = limitResumeWriteTask
        let task = Task { [store] in
            await previous?.value
            try? await store?.setSetting(SavedLimitResume.key(for: sessionID), saved?.value)
        }
        limitResumeWriteTask = task
        return task
    }

    func restoreLimitResumes() async {
        guard let store, let settings = try? await store.settings(prefix: SavedLimitResume.keyPrefix) else { return }
        for (sessionID, saved) in SavedLimitResume.all(in: settings) {
            guard !Task.isCancelled, !changedLimitResumes.contains(sessionID) else { continue }
            let transcript = await transcriptToResume(sessionID)
            // A person may have sent, cancelled or closed the chat while its history was loading.
            guard !Task.isCancelled, !changedLimitResumes.contains(sessionID) else { continue }
            guard let transcript else {
                await saveLimitResume(nil, for: sessionID).value
                continue
            }
            transcript.continueAfterLimitResets(hitAt: saved.hitAt, notBefore: saved.notBefore)
        }
    }

    /// The chat a saved wait belongs to, while it is open, still ends on the refused turn, and has
    /// its worktree on this Mac. `make dev-db` copies the settings and points every workspace at a
    /// root that does not exist, so Bloom Dev must not continue the owner's chats.
    private func transcriptToResume(_ sessionID: SessionID) async -> TranscriptModel? {
        guard let store,
              let session = try? await store.session(id: sessionID), session.archivedAt == nil,
              LimitResume.canWatch(session.agentKind),
              let workspaceID = session.workspaceID,
              let workspace = workspaces.first(where: { $0.id == workspaceID }),
              FileManager.default.fileExists(atPath: workspace.path),
              let tail = try? await store.recentMessages(sessionID: sessionID, limit: SavedLimitResume.rowsToCheck),
              SavedLimitResume.stillApplies(walkingBack: tail.reversed().lazy.map { (kind: $0.kind, payload: $0.payload) })
        else { return nil }
        guard !isArchiving(workspaceID), workspaces.contains(where: { $0.id == workspaceID }) else { return nil }
        return model(for: workspace).transcript(for: session)
    }
}
