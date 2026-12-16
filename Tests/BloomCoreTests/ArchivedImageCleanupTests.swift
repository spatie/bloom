import Foundation
import Testing
@testable import BloomCore

/// Removing images from archived transcripts without changing how they read.
@Suite("Archived image cleanup", .tags(.persistence), .scratchDirectory)
struct ArchivedImageCleanupTests {
    private static let day: TimeInterval = 24 * 60 * 60
    private static let imageBytes = ArchivedImageCleanup.minimumPayloadBytes * 2

    // MARK: - Stripping

    @Test("both copies Claude Code stores are stripped, and the image block stays")
    func stripsBothCopies() throws {
        let payload = try #require(JSONValue.parse(Self.toolResult(base64: "AAAA")))
        let stripped = try #require(ArchivedImageCleanup.stripped(payload))

        let image = try #require(stripped["message"]?["content"]?[0]?["content"]?[0])
        #expect(image["type"]?.stringValue == "image")
        #expect(image["source"]?["data"] == nil)
        #expect(image["source"]?["type"]?.stringValue == "removed")
        #expect(stripped["tool_use_result"]?["file"]?["base64"] == nil)
        #expect(stripped["tool_use_result"]?["file"]?["type"]?.stringValue == "image/png")
    }

    @Test("a payload with nothing to strip is left alone")
    func leavesTextAlone() throws {
        let payload = try #require(JSONValue.parse(#"{"type":"user","message":{"content":[{"type":"text","text":"hi"}]}}"#))
        #expect(ArchivedImageCleanup.stripped(payload) == nil)
    }

    /// What the transcript draws has to be unchanged, which is the whole case for doing this.
    @Test("a stripped result still reads as a result that had an image")
    func stillReadsAsAnImage() throws {
        let payload = try #require(JSONValue.parse(Self.toolResult(base64: "AAAA")))
        let stripped = try #require(ArchivedImageCleanup.stripped(payload))
        let content = stripped["message"]?["content"]?[0]?["content"]
        #expect(AgentEvent.renderToolResultContent(content).hasImages)
    }

    // MARK: - Options

    @Test("each age covers the workspaces archived before it, and every age is offered")
    func optionsByAge() {
        let now = Date()
        let weights = [
            weight(daysAgo: 3, bytes: 100),
            weight(daysAgo: 10, bytes: 20),
            weight(daysAgo: 40, bytes: 5),
        ]
        let bytes = ArchivedImageCleanup.options(weights, now: now).map(\.bytes)
        #expect(bytes == [25, 5, 5, 0])
    }

    // MARK: - Store

    @Test("only old archived images are stripped, and a stripped row is not measured again")
    func storeStripsOnlyOldArchived() async throws {
        let store = try makeTestStore("archive-images")
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r"))
        let old = try await archivedSession(store, repo: repo, name: "old", daysAgo: 40)
        let recent = try await archivedSession(store, repo: repo, name: "recent", daysAgo: 2)
        for session in [old, recent] {
            try await store.appendNext(sessionID: session, kind: .toolResult, payload: Self.bigToolResult())
        }

        #expect(try await store.archivedImageWeights().count == 2)

        let ids = try await store.archivedImageMessageIDs(archivedBefore: Date().addingTimeInterval(-30 * Self.day))
        #expect(ids.count == 1)
        #expect(try await store.stripImages(messageIDs: ids) == 1)

        let remaining = try await store.archivedImageWeights()
        #expect(remaining.count == 1)
        #expect(try await store.stripImages(messageIDs: ids) == 0)
    }

    @Test("a large result without an image, or in a live workspace, offers nothing")
    func storeIgnoresResultsWithoutImages() async throws {
        let store = try makeTestStore("archive-images-none")
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r"))
        let archived = try await archivedSession(store, repo: repo, name: "read", daysAgo: 40)
        try await store.appendNext(sessionID: archived, kind: .toolResult, payload: Self.bigFileRead())
        let live = try await store.upsert(Workspace(
            repoID: repo.id, name: "live", branch: "live", path: "/tmp/live", baseBranch: "main"
        ))
        let liveSession = try await store.upsert(Session(workspaceID: live.id, title: "S", model: "opus")).id
        try await store.appendNext(sessionID: liveSession, kind: .toolResult, payload: Self.bigToolResult())

        #expect(try await store.archivedImageWeights().isEmpty)
        #expect(try await store.archivedImageMessageIDs(archivedBefore: Date()).isEmpty)
    }

    @Test("a stripped row can no longer be found by its base64")
    func storeReindexesStrippedRows() async throws {
        let store = try makeTestStore("archive-images-search")
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r"))
        let session = try await archivedSession(store, repo: repo, name: "searched", daysAgo: 40)
        let base64 = String(repeating: "imagemarker/", count: Self.imageBytes / 12)
        try await store.appendNext(sessionID: session, kind: .toolResult, payload: Data(Self.toolResult(base64: base64).utf8))
        #expect(try await !store.searchTranscripts("imagemarker").isEmpty)

        let ids = try await store.archivedImageMessageIDs(archivedBefore: Date())
        #expect(try await store.stripImages(messageIDs: ids) == 1)
        #expect(try await store.searchTranscripts("imagemarker").isEmpty)
    }

    /// The bytes the store wrote back, decoded the way the transcript decodes them, against the
    /// original. `raw` is the one field allowed to differ.
    @Test("a stripped row decodes to the same tool result it was")
    func storedRowDecodesTheSame() async throws {
        let store = try makeTestStore("archive-images-roundtrip")
        let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r"))
        let session = try await archivedSession(store, repo: repo, name: "old", daysAgo: 40)
        let original = Self.bigToolResult()
        try await store.appendNext(sessionID: session, kind: .toolResult, payload: original)

        let ids = try await store.archivedImageMessageIDs(archivedBefore: Date())
        #expect(try await store.stripImages(messageIDs: ids) == 1)

        let stored = try #require(try await store.messages(sessionID: session).first)
        #expect(stored.payload.count < original.count / 2)
        guard case .toolResult(let before)? = AgentEvent.decode(line: String(decoding: original, as: UTF8.self)),
              case .toolResult(let after)? = AgentEvent.decode(line: String(decoding: stored.payload, as: UTF8.self))
        else {
            Issue.record("both payloads should decode as tool results")
            return
        }
        #expect(after.toolUseID == before.toolUseID)
        #expect(after.text == before.text)
        #expect(after.isError == before.isError)
        #expect(after.hasImages && before.hasImages)
    }

    // MARK: - Helpers

    private func weight(daysAgo: Double, bytes: Int) -> ArchivedImageCleanup.Weight {
        ArchivedImageCleanup.Weight(
            workspaceID: WorkspaceID(UUID().uuidString),
            archivedAt: Date().addingTimeInterval(-daysAgo * Self.day),
            bytes: bytes
        )
    }

    private func archivedSession(
        _ store: Store, repo: Repo, name: String, daysAgo: Double
    ) async throws -> SessionID {
        var workspace = Workspace(
            repoID: repo.id, name: name, branch: name, path: "/tmp/\(name)", baseBranch: "main"
        )
        _ = try await store.upsert(workspace)
        workspace.archive()
        workspace.archivedAt = Date().addingTimeInterval(-daysAgo * Self.day)
        _ = try await store.upsert(workspace)
        return try await store.upsert(Session(workspaceID: workspace.id, title: "S", model: "opus")).id
    }

    private static func bigToolResult() -> Data {
        Data(toolResult(base64: String(repeating: "A", count: imageBytes)).utf8)
    }

    private static func bigFileRead() -> Data {
        let text = String(repeating: "a", count: imageBytes)
        return Data("""
            {"type":"user","message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result",\
            "content":"\(text)"}]}}
            """.utf8)
    }

    /// The shape Claude Code writes for a screenshot: the API block and its own copy.
    private static func toolResult(base64: String) -> String {
        """
        {"type":"user","message":{"role":"user","content":[{"tool_use_id":"t","type":"tool_result",\
        "content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\(base64)"}}]}]},\
        "tool_use_result":{"type":"image","file":{"base64":"\(base64)","type":"image/png"}}}
        """
    }
}
