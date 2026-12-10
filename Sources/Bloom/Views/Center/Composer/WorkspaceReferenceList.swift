import Foundation
import Observation
import BloomCore

/// One workspace's references as the band draws them, re-read whenever the table changes, so a
/// `reference_add` from the agent shows up without the band doing anything.
@MainActor
@Observable
final class WorkspaceReferenceList {
    private(set) var references: [WorkspaceReference] = []
    /// Removed rows still kept for Restore, most recent first.
    private(set) var removed: [WorkspaceReference] = []
    /// When the reader last opened the list. Kept in defaults, not on the workspace row, which has
    /// enough writers already.
    private(set) var seenAt: Date?

    private let workspaceID: WorkspaceID

    init(workspaceID: WorkspaceID) {
        self.workspaceID = workspaceID
        let stored = UserDefaults.standard.double(forKey: seenKey)
        seenAt = stored > 0 ? Date(timeIntervalSince1970: stored) : nil
    }

    var hasUnseen: Bool { WorkspaceReference.hasUnseen(references, removed: removed, since: seenAt) }

    var showsBand: Bool { WorkspaceReference.showsBand(references, removed: removed, since: seenAt) }

    /// Reads, then re-reads on every write to the table until the calling task is cancelled.
    /// Reads only, per the first rule on `StoreChangeHub`.
    func watch(store: Store?) async {
        guard let store else { return }
        await reload(store)
        for await _ in store.changes(of: [.workspaceReferences]) {
            await reload(store)
        }
    }

    func markSeen() {
        let now = Date()
        seenAt = now
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: seenKey)
    }

    /// Nil when it landed, otherwise the sentence to show under the form.
    func add(_ change: WorkspaceReference.Change, store: Store?) async -> String? {
        guard let store else { return Self.noStore }
        do {
            let result = try await store.addReference(change, workspaceID: workspaceID, by: .owner)
            await reload(store)
            if case .full = result {
                return "This workspace already keeps \(WorkspaceReference.maxPerWorkspace) references. Remove one first."
            }
            return nil
        } catch {
            return error.readableMessage
        }
    }

    func edit(
        _ id: WorkspaceReferenceID, _ change: WorkspaceReference.Change, store: Store?
    ) async -> String? {
        guard let store else { return Self.noStore }
        do {
            let result = try await store.editReference(id: id, workspaceID: workspaceID, by: .owner, change)
            await reload(store)
            switch result {
            case .collides(let other): return "“\(other.title)” already links there."
            case .notFound: return "This reference has gone."
            case .edited, .unchanged, .refused: return nil
            }
        } catch {
            return error.readableMessage
        }
    }

    func remove(_ id: WorkspaceReferenceID, store: Store?) async {
        guard let store else { return }
        do {
            _ = try await store.removeReference(id: id, workspaceID: workspaceID, by: .owner)
        } catch {
            // The row stays on screen, which is the truth; there is nothing else to say here.
        }
        await reload(store)
    }

    /// Shown in the new order at once, then written; the hub's reload confirms it.
    func reorder(_ ids: [WorkspaceReferenceID], store: Store?) async {
        guard let store else { return }
        let byID = Dictionary(uniqueKeysWithValues: references.map { ($0.id, $0) })
        references = ids.compactMap { byID[$0] }
        do {
            try await store.reorderReferences(workspaceID: workspaceID, ids: ids)
        } catch {
            // The reload below puts back the order the database actually holds.
        }
        await reload(store)
    }

    /// Puts `moving` in front of `target`, or last. The new order is on screen before this
    /// returns, so a band dropping a chip does not draw the old order for a frame.
    func move(_ moving: WorkspaceReferenceID, before target: WorkspaceReferenceID?, store: Store?) {
        let current = references.map(\.id)
        let ids = WorkspaceReference.reordering(current, moving: moving, before: target)
        guard ids != current else { return }
        let byID = Dictionary(uniqueKeysWithValues: references.map { ($0.id, $0) })
        references = ids.compactMap { byID[$0] }
        Task { await reorder(ids, store: store) }
    }

    func restore(_ id: WorkspaceReferenceID, store: Store?) async -> String? {
        guard let store else { return Self.noStore }
        do {
            let result = try await store.restoreReference(id: id, workspaceID: workspaceID, by: .owner)
            await reload(store)
            if case .full = result {
                return "This workspace already keeps \(WorkspaceReference.maxPerWorkspace) references. Remove one first."
            }
            return nil
        } catch {
            return error.readableMessage
        }
    }

    private func reload(_ store: Store) async {
        do {
            references = try await store.references(workspaceID: workspaceID)
            removed = try await store.removedReferences(workspaceID: workspaceID)
        } catch {
            // Keep what is drawn rather than blank the band over a read that failed once.
        }
    }

    private var seenKey: String { "workspaceReferences.seen.\(workspaceID)" }

    private static let noStore = "Bloom's database is not open."
}
