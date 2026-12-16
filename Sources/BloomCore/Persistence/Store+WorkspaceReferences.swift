import Foundation

/// What `Store.addReference` did, so the caller can say it rather than guess it.
public enum ReferenceAddition: Sendable, Equatable {
    case added(WorkspaceReference)
    /// The same link was already there and the named columns were written over it.
    case updated(previous: WorkspaceReference, current: WorkspaceReference)
    /// The same link was already there and nothing needed writing: it said the same already, or
    /// it is the owner's and the caller is an agent.
    case unchanged(WorkspaceReference)
    /// The link had been removed and is back, with its id and creation date.
    case restored(WorkspaceReference)
    case full
}

/// What `Store.editReference` did.
public enum ReferenceEdit: Sendable, Equatable {
    case edited(previous: WorkspaceReference, current: WorkspaceReference)
    case unchanged(WorkspaceReference)
    case notFound
    /// The row is the owner's and the caller is an agent. Carries the row so the refusal can say
    /// what it is.
    case refused(WorkspaceReference)
    /// Another row of the workspace is already this link.
    case collides(WorkspaceReference)
}

/// What `Store.removeReference` did.
public enum ReferenceRemoval: Sendable, Equatable {
    /// The whole row, because a caller that has it can put it back with one call.
    case removed(WorkspaceReference)
    case notFound
    case refused(WorkspaceReference)
}

/// What `Store.restoreReference` did.
public enum ReferenceRestore: Sendable, Equatable {
    case restored(WorkspaceReference)
    case notFound
    case full
}

extension Store {
    // MARK: - Workspace references

    /// A workspace's live references in the order the band draws them.
    public func references(workspaceID: WorkspaceID) throws -> [WorkspaceReference] {
        WorkspaceReference.ordered(try allReferences(workspaceID: workspaceID).filter { $0.removal == nil })
    }

    /// Removed references still kept for Restore, most recently removed first.
    public func removedReferences(workspaceID: WorkspaceID) throws -> [WorkspaceReference] {
        try allReferences(workspaceID: workspaceID)
            .filter { $0.removal != nil }
            .sorted { ($0.removal?.at ?? .distantPast) > ($1.removal?.at ?? .distantPast) }
    }

    /// Adds a reference, or writes the named columns over the one that is already that link.
    /// A removed link comes back as it was; an agent re-adding the owner's link leaves the
    /// owner's wording alone.
    public func addReference(
        _ change: WorkspaceReference.Change,
        workspaceID: WorkspaceID,
        by caller: WorkspaceReference.Source,
        at date: Date = Date()
    ) throws -> ReferenceAddition {
        // The tools refuse a blank title first; a caller that skipped that gets an error.
        guard let fresh = change.inserted(into: workspaceID, by: caller, at: date) else {
            throw SQLiteError(message: "A reference needs a title.", sql: nil)
        }
        let all = try allReferences(workspaceID: workspaceID)
        let liveCount = all.count { $0.removal == nil }

        if let match = all.first(where: { $0.dedupKey == fresh.dedupKey }) {
            if match.removal != nil {
                guard liveCount < WorkspaceReference.maxPerWorkspace else { return .full }
                var revived = match.mayBeChanged(by: caller)
                    ? match.applying(change, by: caller, at: date) ?? match
                    : match
                revived.removal = nil
                revived.sortOrder = Self.nextSortOrder(all)
                try writeReferenceRow(revived)
                return .restored(revived)
            }
            guard match.mayBeChanged(by: caller) else { return .unchanged(match) }
            guard let next = match.applying(change, by: caller, at: date) else { return .unchanged(match) }
            try writeReferenceRow(next)
            return .updated(previous: match, current: next)
        }

        guard liveCount < WorkspaceReference.maxPerWorkspace else { return .full }
        var placed = fresh
        placed.sortOrder = Self.nextSortOrder(all)
        try insertReferenceRow(placed)
        return .added(placed)
    }

    /// Live rows only. An id from another workspace is `.notFound`, so a leaked id reaches nothing.
    public func editReference(
        id: WorkspaceReferenceID,
        workspaceID: WorkspaceID,
        by caller: WorkspaceReference.Source,
        _ change: WorkspaceReference.Change,
        at date: Date = Date()
    ) throws -> ReferenceEdit {
        let all = try allReferences(workspaceID: workspaceID)
        guard let row = all.first(where: { $0.id == id && $0.removal == nil }) else { return .notFound }
        guard row.mayBeChanged(by: caller) else { return .refused(row) }
        guard let next = row.applying(change, by: caller, at: date) else { return .unchanged(row) }
        if let other = all.first(where: { $0.id != id && $0.dedupKey == next.dedupKey }) {
            guard other.removal != nil else { return .collides(other) }
            // A removed row holding the same link would trip the unique index; the live edit wins.
            try db.run("DELETE FROM workspace_references WHERE id = ?", [.text(other.id)])
        }
        try writeReferenceRow(next)
        return .edited(previous: row, current: next)
    }

    /// Marks the row removed rather than deleting it, so it can be restored.
    public func removeReference(
        id: WorkspaceReferenceID,
        workspaceID: WorkspaceID,
        by caller: WorkspaceReference.Source,
        at date: Date = Date()
    ) throws -> ReferenceRemoval {
        let all = try allReferences(workspaceID: workspaceID)
        guard var row = all.first(where: { $0.id == id && $0.removal == nil }) else { return .notFound }
        guard row.mayBeChanged(by: caller) else { return .refused(row) }
        row.removal = WorkspaceReference.Removal(at: date, by: caller)
        try writeReferenceRow(row)
        try pruneRemovedReferences(workspaceID: workspaceID)
        return .removed(row)
    }

    /// Brings a removed row back. The owner restoring it makes it theirs, as an edit would.
    public func restoreReference(
        id: WorkspaceReferenceID,
        workspaceID: WorkspaceID,
        by caller: WorkspaceReference.Source,
        at date: Date = Date()
    ) throws -> ReferenceRestore {
        let all = try allReferences(workspaceID: workspaceID)
        guard var row = all.first(where: { $0.id == id && $0.removal != nil }) else { return .notFound }
        guard all.count(where: { $0.removal == nil }) < WorkspaceReference.maxPerWorkspace else { return .full }
        row.removal = nil
        row.sortOrder = Self.nextSortOrder(all)
        row.source = caller == .owner ? .owner : row.source
        row.updatedAt = date
        try writeReferenceRow(row)
        return .restored(row)
    }

    /// Writes the owner's order, `sort_order` and nothing else, in one transaction so the band
    /// never reads a half written order. Ids from another workspace match no row.
    public func reorderReferences(workspaceID: WorkspaceID, ids: [WorkspaceReferenceID]) throws {
        guard !ids.isEmpty else { return }
        try db.transaction {
            for (index, id) in ids.enumerated() {
                try db.run(
                    "UPDATE workspace_references SET sort_order = ? WHERE id = ? AND workspace_id = ?",
                    [.int(Int64(index)), .text(id), .text(workspaceID)]
                )
            }
        }
    }

    // MARK: - Rows

    private nonisolated static func nextSortOrder(_ rows: [WorkspaceReference]) -> Int {
        (rows.filter { $0.removal == nil }.map(\.sortOrder).max() ?? -1) + 1
    }

    private func insertReferenceRow(_ row: WorkspaceReference) throws {
        try db.run(
            """
            INSERT INTO workspace_references (
                id, workspace_id, kind, title, url, detail, dedup_key, source, created_at, updated_at,
                removed_at, removed_by, sort_order
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [
                .text(row.id), .text(row.workspaceID), .text(row.kind.rawValue), .text(row.title),
                row.url.map { .text($0) } ?? .null, .text(row.detail), .text(row.dedupKey),
                .text(row.source.rawValue),
                .double(row.createdAt.timeIntervalSince1970),
                .double(row.updatedAt.timeIntervalSince1970),
            ] + Self.removalValues(row) + [.int(Int64(row.sortOrder))]
        )
    }

    private func writeReferenceRow(_ row: WorkspaceReference) throws {
        try db.run(
            """
            UPDATE workspace_references
            SET kind = ?, title = ?, url = ?, detail = ?, dedup_key = ?, source = ?, updated_at = ?,
                removed_at = ?, removed_by = ?, sort_order = ?
            WHERE id = ?
            """,
            [
                .text(row.kind.rawValue), .text(row.title), row.url.map { .text($0) } ?? .null,
                .text(row.detail), .text(row.dedupKey), .text(row.source.rawValue),
                .double(row.updatedAt.timeIntervalSince1970),
            ] + Self.removalValues(row) + [.int(Int64(row.sortOrder)), .text(row.id)]
        )
    }

    private nonisolated static func reference(from row: Row) -> WorkspaceReference {
        WorkspaceReference(
            id: WorkspaceReferenceID(row.string("id") ?? ""),
            workspaceID: WorkspaceID(row.string("workspace_id") ?? ""),
            kind: row.string("kind").flatMap(WorkspaceReference.Kind.init(rawValue:)) ?? .other,
            title: row.string("title") ?? "",
            url: row.string("url"),
            detail: row.string("detail") ?? "",
            // A bad value falls to the less trusted source, never promoted to the owner's.
            source: row.string("source").flatMap(WorkspaceReference.Source.init(rawValue:)) ?? .agent,
            createdAt: row.date("created_at") ?? Date(),
            updatedAt: row.date("updated_at") ?? Date(),
            removal: row.date("removed_at").map {
                WorkspaceReference.Removal(
                    at: $0,
                    by: row.string("removed_by").flatMap(WorkspaceReference.Source.init(rawValue:)) ?? .agent
                )
            },
            sortOrder: Int(row.int("sort_order") ?? 0)
        )
    }

    private nonisolated static func removalValues(_ row: WorkspaceReference) -> [SQLValue] {
        guard let removal = row.removal else { return [.null, .null] }
        return [.double(removal.at.timeIntervalSince1970), .text(removal.by.rawValue)]
    }

    private func allReferences(workspaceID: WorkspaceID) throws -> [WorkspaceReference] {
        try db.query(
            "SELECT * FROM workspace_references WHERE workspace_id = ?", [.text(workspaceID)]
        ).map(Self.reference(from:))
    }

    /// Keeps the most recently removed rows and deletes the rest for good.
    private func pruneRemovedReferences(workspaceID: WorkspaceID) throws {
        try db.run(
            """
            DELETE FROM workspace_references
            WHERE workspace_id = ? AND removed_at IS NOT NULL AND id NOT IN (
                SELECT id FROM workspace_references
                WHERE workspace_id = ? AND removed_at IS NOT NULL
                ORDER BY removed_at DESC LIMIT ?
            )
            """,
            [.text(workspaceID), .text(workspaceID), .int(Int64(WorkspaceReference.maxRemovedPerWorkspace))]
        )
    }
}
