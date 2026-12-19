import Testing
import Foundation
@testable import BloomCore

/// A `tool_call` or `tool_call_update` as Vibe 3.2.7's `session_updates.py` builds one.
private func vibeCall(
    _ kind: String,
    id: String = "call_1",
    toolName: String? = nil,
    effectKind: String? = nil,
    status: String? = nil,
    title: String? = nil,
    rawInput: JSONValue? = nil,
    text: String? = nil
) -> GrokSessionUpdate {
    var meta: [String: JSONValue] = [:]
    if let toolName { meta["tool_name"] = .string(toolName) }
    if let effectKind { meta["effect_kind"] = .string(effectKind) }
    let members: [String: JSONValue?] = [
        "sessionUpdate": .string(kind),
        "toolCallId": .string(id),
        "status": status.map(JSONValue.string),
        "title": title.map(JSONValue.string),
        "rawInput": rawInput,
        "content": text.map { .array([.object([
            "type": .string("content"),
            "content": .object(["type": .string("text"), "text": .string($0)]),
        ])]) },
        "_meta": meta.isEmpty ? nil : .object(meta),
    ]
    let params = JSONValue.object(["sessionId": .string("s"), "update": .object(omittingNil: members)])
    return GrokSessionUpdate.decode(params: params)!
}

private func toolUses(_ events: [AgentEvent]) -> [AgentToolUse] {
    events.compactMap { if case .toolUse(let use) = $0 { use } else { nil } }
}

private func toolResults(_ events: [AgentEvent]) -> [AgentToolResult] {
    events.compactMap { if case .toolResult(let result) = $0 { result } else { nil } }
}

@Suite("Mistral translation")
struct MistralTranslationTests {
    @Test("session ready becomes a stored init line naming Mistral")
    func sessionReadyIsInit() {
        var translation = MistralTranslation(context: MistralTranslation.Context(cwd: "/tmp/w", permissionMode: "auto"))
        let events = translation.translate(.sessionReady(MistralSession(id: "sess-1", currentModelID: "mistral-large-4-0")))
        guard case .initialized(let value) = events.first else {
            Issue.record("expected init")
            return
        }
        #expect(value.agentKind == .mistral)
        #expect(value.model == "mistral-large-4-0")
        #expect(JSONValue.parse(value.raw)?["agent_kind"]?.stringValue == "mistral")
    }

    @Test("Vibe's tool names land on the names Bloom's presenters know")
    func toolNames() {
        let cases: [(String?, String?, String)] = [
            ("read_file", "file_read", "Read"),
            ("write_file", "file_write", "Write"),
            ("edit", "file_edit", "Edit"),
            ("bash", "shell", "Bash"),
            ("grep", "file_search", "Grep"),
            ("web_fetch", "web_fetch", "WebFetch"),
            ("task", "subagent", "Task"),
            // A renamed tool still draws as what it does.
            ("run_shell_v2", "shell", "Bash"),
            ("bloom-workspace-bridge_workspace_list", "tool", "mcp__bloom-workspace-bridge__workspace_list"),
            ("linear_create_issue", "tool", "linear_create_issue"),
        ]
        for (tool, effect, expected) in cases {
            let call = GrokToolCall.decode(vibeCall("tool_call", toolName: tool, effectKind: effect).raw, isUpdate: false)
            #expect(MistralTranslation.toolName(for: call) == expected)
        }
    }

    @Test("a subagent's task is lifted onto the keys the Task row reads")
    func subagentInput() {
        let call = GrokToolCall.decode(vibeCall(
            "tool_call", toolName: "task", effectKind: "subagent",
            rawInput: .object(["task": .string("find it"), "agent": .string("explore")])
        ).raw, isUpdate: false)
        let input = MistralTranslation.input(for: call)
        #expect(input["prompt"]?.stringValue == "find it")
        #expect(input["subagent_type"]?.stringValue == "explore")
        #expect(input[MistralTranslation.itemKey] != nil)
    }

    @Test("streamed shell output is appended, not replaced, and the result holds all of it")
    func shellOutputAppends() {
        var translation = MistralTranslation()
        _ = translation.translate(.sessionReady(MistralSession(id: "s")))
        let start = translation.translate(.update(vibeCall(
            "tool_call", toolName: "bash", effectKind: "shell", status: "pending",
            title: "ls", rawInput: .object(["command": .string("ls")])
        )))
        #expect(toolUses(start).first?.name == "Bash")
        #expect(toolUses(start).first?.input["command"]?.stringValue == "ls")
        _ = translation.translate(.update(vibeCall("tool_call_update", status: "in_progress", text: "a.txt\n")))
        _ = translation.translate(.update(vibeCall("tool_call_update", status: "in_progress", text: "b.txt\n")))
        let done = translation.translate(.update(vibeCall("tool_call_update", status: "completed")))
        let result = toolResults(done).first
        #expect(result?.text == "a.txt\nb.txt\n")
        #expect(result?.isError == false)
    }

    @Test("a permission request naming only an id is completed from the call already announced")
    func permissionCallIsCompleted() {
        var translation = MistralTranslation()
        _ = translation.translate(.update(vibeCall(
            "tool_call", toolName: "edit", effectKind: "file_edit", status: "pending",
            title: "Edit a.swift", rawInput: .object(["file_path": .string("/tmp/w/a.swift")])
        )))
        let request = GrokPermissionRequest(
            id: .number(3), sessionID: "s",
            toolCall: GrokToolCall.decode(.object(["toolCallId": .string("call_1")]), isUpdate: false),
            options: [], raw: Data()
        )
        let call = translation.call(answering: request)
        #expect(MistralTranslation.toolName(for: call) == "Edit")
        #expect(call.title == "Edit a.swift")
        let ask = MistralPermission.ask(for: request, call: call)
        #expect(ask.toolName == "Edit")
        #expect(ask.input["file_path"]?.stringValue == "/tmp/w/a.swift")
        #expect(ask.toolUseID == "call_1")
    }

    @Test("usage reaches the result: context from usage_update, output from the prompt reply")
    func usage() {
        var translation = MistralTranslation()
        _ = translation.translate(.update(GrokSessionUpdate.decode(params: .object([
            "sessionId": .string("s"),
            "update": .object([
                "sessionUpdate": .string("usage_update"), "used": .integer(1200), "size": .integer(1_048_576),
            ]),
        ]))!))
        let events = translation.translate(.promptCompleted(GrokPromptResult(
            requestID: .number(2), sessionID: "s", stopReason: "end_turn",
            raw: .object(["stopReason": .string("end_turn"), "usage": .object(["outputTokens": .integer(40)])])
        )))
        guard case .result(let result) = events.last else {
            Issue.record("expected a result")
            return
        }
        #expect(!result.isError)
        #expect(result.usage.inputTokens == 1200)
        #expect(result.usage.outputTokens == 40)
        #expect(result.usage.contextTokens == 1_048_576)
    }
}

@Suite("Mistral permission")
struct MistralPermissionTests {
    private func request(_ ids: [(String, String)]) -> GrokPermissionRequest {
        GrokPermissionRequest(
            id: .number(1), sessionID: "s",
            toolCall: GrokToolCall.decode(.object([
                "toolCallId": .string("c"), "_meta": .object(["tool_name": .string("bash")]),
            ]), isUpdate: false),
            options: ids.map { GrokPermissionOption(id: $0.0, name: $0.0, kind: $0.1) },
            raw: Data()
        )
    }

    private var plain: GrokPermissionRequest {
        request([
            ("allow_once", "allow_once"),
            ("allow_always", "allow_always"),
            ("allow_always_permanent", "allow_always"),
            ("reject_once", "reject_once"),
        ])
    }

    @Test("a session or project grant is the session option, never the one that edits Vibe's config")
    func neverPermanent() {
        #expect(MistralPermission.optionID(for: .allow(scope: .session), in: plain) == "allow_always")
        #expect(MistralPermission.optionID(for: .allow(scope: .project), in: plain) == "allow_always")
        let pathScoped = request([
            ("allow_once", "allow_once"),
            ("allow_session_exact", "allow_always"),
            ("allow_session_directory_recursive", "allow_always"),
            ("allow_permanent_exact", "allow_always"),
            ("reject_once", "reject_once"),
        ])
        #expect(MistralPermission.optionID(for: .allow(scope: .session), in: pathScoped) == "allow_session_exact")
        let onlyPermanent = request([("allow_once", "allow_once"), ("allow_always_permanent", "allow_always")])
        #expect(MistralPermission.optionID(for: .allow(scope: .session), in: onlyPermanent) == "allow_once")
    }

    @Test("once is once, and every deny is reject_once")
    func onceAndDeny() {
        #expect(MistralPermission.optionID(for: .allow(scope: .once), in: plain) == "allow_once")
        #expect(MistralPermission.optionID(for: .deny(message: "", endsTurn: true), in: plain) == "reject_once")
        #expect(MistralPermission.optionID(for: .deny(message: "", endsTurn: false), in: plain) == "reject_once")
    }

    @Test("an option Vibe did not offer is never invented")
    func neverInvented() {
        let allowOnly = request([("allow_once", "allow_once")])
        #expect(MistralPermission.optionID(for: .deny(message: "", endsTurn: false), in: allowOnly) == nil)
    }

    @Test("the session rule is offered only when a session option exists")
    func widening() {
        #expect(MistralPermission.ask(for: plain).canWiden)
        let onceOnly = request([("allow_once", "allow_once"), ("reject_once", "reject_once")])
        #expect(!MistralPermission.ask(for: onceOnly).canWiden)
        #expect(MistralPermission.ask(for: plain).requestID.hasPrefix("mistral:"))
    }
}

@Suite("Mistral account")
struct MistralAccountTests {
    @Test("only whether .env names the key leaves the file, and an empty assignment is no key")
    func envKey() {
        #expect(AgentCatalog.envNamesAPIKey(Data("MISTRAL_API_KEY=abc\n".utf8)))
        #expect(AgentCatalog.envNamesAPIKey(Data("export MISTRAL_API_KEY=\"abc\"".utf8)))
        #expect(!AgentCatalog.envNamesAPIKey(Data("MISTRAL_API_KEY=\n".utf8)))
        #expect(!AgentCatalog.envNamesAPIKey(Data("OTHER=1\n".utf8)))
    }

    @Test("signed out shows nothing; a sign-in shows the method and never a value")
    func details() {
        #expect(AgentCatalog.mistralDetails(auth: .init(), version: "3.2.7", apiKeyIsSet: false).isEmpty)
        let oidc = AgentCatalog.mistralDetails(
            auth: .init(mechanism: "oidc", hasBrowserSignIn: true), version: "3.2.7", apiKeyIsSet: false
        )
        #expect(oidc.first { $0.label == "Login method" }?.value == "Mistral sign-in")
        #expect(oidc.first { $0.label == "Account" }?.value == "unknown")
        let key = AgentCatalog.mistralDetails(auth: .init(), version: nil, apiKeyIsSet: true)
        #expect(key.first { $0.label == "Login method" }?.value == "API key (MISTRAL_API_KEY set)")
        #expect(AgentCatalog.decodeMistralMechanism(Data(#"{"version":1,"mechanism":"api_key"}"#.utf8)) == "api_key")
    }

    @Test("the owner's command registers the shim as a stdio server in Vibe's user config")
    func ownerCommand() {
        let attachment = BridgeAttachment(
            shimPath: "/Apps/Bloom Dev.app/bridge", socketPath: "/tmp/s", token: "t", role: .owner
        )
        let command = BridgeRegistration.ownerMistralAddCommand(attachment)
        #expect(command.hasPrefix("vibe mcp add "))
        #expect(command.contains("--transport stdio --command '/Apps/Bloom Dev.app/bridge'"))
        #expect(command.contains("--env 'BLOOM_BRIDGE_SOCKET=/tmp/s'"))
    }
}
