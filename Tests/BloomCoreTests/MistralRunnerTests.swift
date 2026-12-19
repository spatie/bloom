import Testing
import Foundation
@testable import BloomCore

private func makeMistralSession(
    _ store: Store,
    model: String = "mistral-large-4-0",
    effort: String = "high",
    permissionMode: PermissionMode = .auto,
    agentSessionID: String? = nil
) async throws -> Session {
    let repo = try await store.upsert(Repo(name: "r", path: "/tmp/r-\(UUID().uuidString)"))
    let workspace = try await store.upsert(Workspace(
        repoID: repo.id, name: "w", branch: "b", path: "/tmp/w", baseBranch: "main"
    ))
    return try await store.upsert(Session(
        workspaceID: workspace.id,
        agentSessionID: agentSessionID,
        model: model,
        effort: effort,
        agentKind: .mistral,
        permissionMode: permissionMode
    ))
}

private func makeRunner(store: Store, session: Session, box: ProcessBox) -> MistralRunner {
    MistralRunner(workspacePath: "/tmp/w", session: session, store: store, makeClient: { configuration in
        MistralClient(configuration: configuration, makeProcess: box.factory)
    })
}

private func scriptedVibeBox() -> ProcessBox {
    let box = ProcessBox()
    box.reply(to: "initialize", with: .object(["protocolVersion": .integer(1)]))
    box.reply(to: "session/new", with: mistralSessionResult())
    box.reply(to: "session/resume", with: mistralSessionResult(id: nil))
    box.reply(to: "session/set_mode", with: .object([:]))
    box.reply(to: "session/set_config_option", with: .object([:]))
    box.reply(to: "session/close", with: .object([:]))
    box.ignore("session/prompt")
    return box
}

private func eventually(
    _ description: String,
    within seconds: Double = 30,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @Sendable () async -> Bool
) async {
    // A cap on infinity, not a measurement: what it guards against is a call that never lands.
    await waitUntil(Comment(rawValue: description), within: .seconds(seconds), sourceLocation: sourceLocation, condition)
}

private func sent(_ process: ScriptedCodexProcess, _ method: String) -> [JSONValue] {
    process.stdin.compactMap(JSONValue.parse).filter { $0["method"]?.stringValue == method }
}

private func toolCallLine(id: String) -> String {
    MistralOutgoing.notification(method: "session/update", params: .object([
        "sessionId": .string("sess-1"),
        "update": .object([
            "sessionUpdate": .string("tool_call"),
            "toolCallId": .string(id),
            "title": .string("ls"),
            "kind": .string("execute"),
            "status": .string("pending"),
            "rawInput": .object(["command": .string("ls")]),
            "_meta": .object(["tool_name": .string("bash"), "effect_kind": .string("shell")]),
        ]),
    ]))
}

/// The request as Vibe sends it for the session's own call: the id, and nothing else.
private func permissionLine(id: Int, callID: String) -> String {
    let params = JSONValue.object([
        "sessionId": .string("sess-1"),
        "toolCall": .object(["toolCallId": .string(callID)]),
        "options": .array([
            .object(["optionId": .string("allow_once"), "name": .string("Allow once"), "kind": .string("allow_once")]),
            .object(["optionId": .string("allow_always"), "name": .string("Allow for remainder of this session"), "kind": .string("allow_always")]),
            .object(["optionId": .string("allow_always_permanent"), "name": .string("Always allow"), "kind": .string("allow_always")]),
            .object(["optionId": .string("reject_once"), "name": .string("Deny"), "kind": .string("reject_once")]),
        ]),
    ])
    return "{\"jsonrpc\":\"2.0\",\"id\":\(id),\"method\":\"session/request_permission\",\"params\":\(params.compactJSON)}"
}

@Suite(.scratchDirectory)
struct MistralRunnerTests {
    @Test("a first send opens a session, stores its id and prompts, sending no setting it already has")
    func firstSendOpensASession() async throws {
        let store = try makeTestStore("mistral-first-send")
        let session = try await makeMistralSession(store, permissionMode: .acceptEdits)
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("hello")
        await eventually("session id stored") {
            (try? await store.session(id: session.id)?.agentSessionID) == "sess-1"
        }
        #expect(box.process.sentMethods.contains("session/new"))
        #expect(box.process.sentMethods.contains("session/prompt"))
        // Accept edits is Vibe's own default, and the model and level match too.
        #expect(sent(box.process, "session/set_mode").isEmpty)
        #expect(sent(box.process, "session/set_config_option").isEmpty)
        let bridge = sent(box.process, "session/new").first?["params"]?["mcpServers"]
        #expect(bridge?.arrayValue?.isEmpty == true)
        #expect(try await store.messages(sessionID: session.id).contains { $0.kind == .user })
    }

    @Test("the chat's mode, model and level are applied when they differ from the session's")
    func settingsApplied() async throws {
        let store = try makeTestStore("mistral-settings")
        let session = try await makeMistralSession(
            store, model: "devstral-small", effort: "low", permissionMode: .bypassPermissions
        )
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("go")
        #expect(sent(box.process, "session/set_mode").first?["params"]?["modeId"]?.stringValue == "auto-approve")
        let options = sent(box.process, "session/set_config_option").compactMap(\.["params"])
        #expect(options.map { $0["configId"]?.stringValue } == ["model", "thinking"])
        #expect(options.map { $0["value"]?.stringValue } == ["devstral-small", "low"])
    }

    @Test("a stored session id is resumed rather than started")
    func resumeUsesTheStoredID() async throws {
        let store = try makeTestStore("mistral-resume")
        let session = try await makeMistralSession(store, agentSessionID: "sess-1")
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("again")
        #expect(sent(box.process, "session/resume").first?["params"]?["sessionId"]?.stringValue == "sess-1")
        #expect(!box.process.sentMethods.contains("session/new"))
    }

    @Test("signed out, the send fails with the command to sign in rather than an RPC error")
    func signedOut() async throws {
        let store = try makeTestStore("mistral-signed-out")
        let session = try await makeMistralSession(store)
        let box = scriptedVibeBox()
        box.fail("session/new", code: -32000, message: "Sign in to Mistral to continue.")
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        do {
            try await runner.send("hello")
            Issue.record("expected the send to be refused")
        } catch let refusal as MistralSessionRefusal {
            #expect(refusal.needsSignIn)
            #expect(refusal.readableMessage.contains("vibe-acp --setup"))
        }
        #expect(!box.process.sentMethods.contains("session/prompt"))
    }

    @Test("a permission naming only an id is asked about the announced call, and a session grant is never permanent")
    func permissionUsesTheAnnouncedCall() async throws {
        let store = try makeTestStore("mistral-permission")
        let session = try await makeMistralSession(store)
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("list it")
        box.process.emit(toolCallLine(id: "call_1"))
        box.process.emit(permissionLine(id: 7, callID: "call_1"))
        await eventually("the question to be stored") {
            ((try? await store.pendingPermissionAsks(sessionID: session.id)) ?? []).count == 1
        }
        let stored = try #require(try await store.pendingPermissionAsks(sessionID: session.id).first)
        #expect(stored.ask.toolName == "Bash")
        #expect(stored.ask.input["command"]?.stringValue == "ls")

        await runner.answer(requestID: stored.id, decision: .allow(scope: .session))
        let answer = box.process.stdin.compactMap(JSONValue.parse).first { $0["id"]?.intValue == 7 }
        #expect(answer?["result"]?["outcome"]?["optionId"]?.stringValue == "allow_always")
    }

    @Test("Stop answers a pending permission as cancelled and sends session/cancel")
    func stopAnswersPermissionAsCancelled() async throws {
        let store = try makeTestStore("mistral-stop-permission")
        let session = try await makeMistralSession(store)
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("run it")
        box.process.emit(toolCallLine(id: "call_1"))
        box.process.emit(permissionLine(id: 7, callID: "call_1"))
        await eventually("the question to be stored") {
            ((try? await store.pendingPermissionAsks(sessionID: session.id)) ?? []).isEmpty == false
        }

        runner.cancelNow()
        await eventually("the cancelled answer and the cancel to reach the server") {
            box.process.stdin.contains { $0.contains("\"outcome\":\"cancelled\"") }
                && box.process.sentMethods.contains("session/cancel")
        }
        #expect(!box.process.stdin.contains { $0.contains("reject_once") })
        await eventually("the question to be filed as stopped") {
            ((try? await store.permissionAskDecisions(sessionID: session.id)) ?? [:])
                .values.contains(PermissionAskOutcome.stopped)
        }
    }

    @Test("Deny and stop the turn refuses the call and then cancels the turn")
    func denyAndStop() async throws {
        let store = try makeTestStore("mistral-deny-stop")
        let session = try await makeMistralSession(store)
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("run it")
        box.process.emit(toolCallLine(id: "call_1"))
        box.process.emit(permissionLine(id: 7, callID: "call_1"))
        await eventually("the question to be stored") {
            ((try? await store.pendingPermissionAsks(sessionID: session.id)) ?? []).count == 1
        }
        let stored = try #require(try await store.pendingPermissionAsks(sessionID: session.id).first)
        await runner.answer(requestID: stored.id, decision: .deny(message: "", endsTurn: true))
        let answer = box.process.stdin.compactMap(JSONValue.parse).first { $0["id"]?.intValue == 7 }
        #expect(answer?["result"]?["outcome"]?["optionId"]?.stringValue == "reject_once")
        await eventually("the turn to be cancelled") {
            box.process.sentMethods.contains("session/cancel")
        }
    }

    @Test("a plain deny leaves the turn running")
    func plainDenyContinues() async throws {
        let store = try makeTestStore("mistral-deny")
        let session = try await makeMistralSession(store)
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("run it")
        box.process.emit(toolCallLine(id: "call_1"))
        box.process.emit(permissionLine(id: 7, callID: "call_1"))
        await eventually("the question to be stored") {
            ((try? await store.pendingPermissionAsks(sessionID: session.id)) ?? []).count == 1
        }
        let stored = try #require(try await store.pendingPermissionAsks(sessionID: session.id).first)
        await runner.answer(requestID: stored.id, decision: .deny(message: "", endsTurn: false))
        #expect(!box.process.sentMethods.contains("session/cancel"))
        #expect(try await store.session(id: session.id)?.state == .running)
    }

    @Test("a cancelled prompt's reply does not complete the next send")
    func cancelledPromptDoesNotCompleteTheNextTurn() async throws {
        let store = try makeTestStore("mistral-cancel-then-send")
        let session = try await makeMistralSession(store)
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("one")
        runner.cancelNow()
        await eventually("session/cancel") { box.process.sentMethods.contains("session/cancel") }
        try await runner.send("two")
        let ids = sent(box.process, "session/prompt").compactMap { $0["id"] }
        #expect(ids.count == 2)

        box.process.emit("{\"id\":\(ids[0].compactJSON),\"result\":{\"stopReason\":\"cancelled\"}}")
        box.process.emit("{\"id\":\(ids[1].compactJSON),\"result\":{\"stopReason\":\"end_turn\"}}")
        await eventually("the second turn to settle") {
            (try? await store.session(id: session.id))?.state == .idle
        }
        let rows = try await store.messages(sessionID: session.id)
        // One result row: the cancelled prompt's late reply was not taken for the second turn's.
        #expect(rows.filter { $0.kind == .result }.count == 1)
    }

    @Test("a dead process is replaced on the next send, which resumes the stored session")
    func closedProcessReconnectsOnTheNextSend() async throws {
        let store = try makeTestStore("mistral-closed-then-send")
        let session = try await makeMistralSession(store)
        let box = scriptedVibeBox()
        let runner = makeRunner(store: store, session: session, box: box)
        defer { runner.terminateNow() }

        try await runner.send("hello")
        box.process.endOutput()
        await eventually("the dead turn to be filed") {
            (try? await store.session(id: session.id))?.state == .failed
        }

        try await runner.send("again")
        #expect(box.processes.count == 2)
        #expect(box.processes[1].sentMethods.contains("session/resume"))
        #expect(box.processes[1].sentMethods.contains("session/prompt"))
    }
}
