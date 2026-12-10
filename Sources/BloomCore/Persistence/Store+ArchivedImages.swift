import Foundation

/// Finding and stripping the images archived transcripts still carry. See `ArchivedImageCleanup`.
extension Store {
    /// Large tool results in archived workspaces, answered from `messages_session_size` alone.
    ///
    /// `INDEXED BY` because without statistics the planner chose a scan of the messages table,
    /// which is the whole 4 GB read to find a few thousand rows.
    static let archivedLargeToolResultsSQL = """
        FROM workspaces w
        JOIN sessions s ON s.workspace_id = w.id
        JOIN messages m INDEXED BY messages_session_size ON m.session_id = s.id
        WHERE w.state = 'archived'
          AND m.kind = 'toolResult'
          AND length(m.payload) >= \(ArchivedImageCleanup.minimumPayloadBytes)
        """

    /// What each archived workspace's images weigh, read from the index without opening a payload.
    ///
    /// An estimate, and shown as one. It counts every large tool result rather than only those
    /// holding an image, and the whole payload rather than the base64. On the owner's database the
    /// large results without an image were 27 MB against 1.8 GB with one, and a stripped result
    /// drops under the size floor, so it stops being counted. Asking `instr` instead would read
    /// every large payload each time Archived is shown.
    public func archivedImageWeights() throws -> [ArchivedImageCleanup.Weight] {
        try db.query("""
            SELECT w.id AS wid, w.archived_at AS archived_at, SUM(length(m.payload)) AS bytes
            \(Self.archivedLargeToolResultsSQL)
            GROUP BY w.id
            """).compactMap { row in
            guard let id = row.string("wid"), let archivedAt = row.date("archived_at") else { return nil }
            return ArchivedImageCleanup.Weight(
                workspaceID: WorkspaceID(id),
                archivedAt: archivedAt,
                bytes: Int(row.int("bytes") ?? 0)
            )
        }
    }

    /// The ids to hand `stripImages` in batches, read once so the batches need no cursor.
    ///
    /// Exact where the weights are not: this opens the large payloads, once, when somebody has
    /// asked for the removal. Requiring base64 keeps a row already stripped out of the next run.
    public func archivedImageMessageIDs(archivedBefore cutoff: Date) throws -> [Int64] {
        try db.query("""
            SELECT m.id AS id
            \(Self.archivedLargeToolResultsSQL)
              AND w.archived_at <= ?
              AND instr(m.payload, '"type":"image"') > 0
              AND (instr(m.payload, '"type":"base64"') > 0 OR instr(m.payload, '"base64":"') > 0)
            """,
            [.double(cutoff.timeIntervalSince1970)]
        ).compactMap { $0.int("id") }
    }

    /// Rewrites these messages without their image bytes, in one transaction, and returns how
    /// many changed.
    ///
    /// Callers pass small batches. Each payload is read whole and written back, so a batch is as
    /// long as the store answers nothing else, and one call over every image measured in seconds.
    ///
    /// The search index is not touched: it holds the text, and the text has not changed.
    public func stripImages(messageIDs: [Int64]) throws -> Int {
        guard !messageIDs.isEmpty else { return 0 }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let placeholders = Array(repeating: "?", count: messageIDs.count).joined(separator: ", ")
        return try db.transaction {
            var rewritten = 0
            let rows = try db.query(
                "SELECT id, payload FROM messages WHERE id IN (\(placeholders))",
                messageIDs.map { .int($0) }
            )
            for row in rows {
                guard let id = row.int("id"), let data = row.data("payload"),
                      let payload = JSONValue.parse(data),
                      let stripped = ArchivedImageCleanup.stripped(payload) else { continue }
                try db.run(
                    "UPDATE messages SET payload = ? WHERE id = ?",
                    [.blob(try encoder.encode(stripped)), .int(id)]
                )
                rewritten += 1
            }
            return rewritten
        }
    }
}
