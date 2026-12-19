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
) -> MistralSessionUpdate {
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
    return MistralSessionUpdate.decode(params: params)!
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
            let call = MistralToolCall.decode(vibeCall("tool_call", toolName: tool, effectKind: effect).raw, isUpdate: false)
            #expect(MistralTranslation.toolName(for: call) == expected)
        }
    }

    @Test("a subagent's task is lifted onto the keys the Task row reads")
    func subagentInput() {
        let call = MistralToolCall.decode(vibeCall(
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
        let request = MistralPermissionRequest(
            id: .number(3), sessionID: "s",
            toolCall: MistralToolCall.decode(.object(["toolCallId": .string("call_1")]), isUpdate: false),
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

    /// Frames copied from a live `vibe-acp` 3.2.7 session on 2026-12-19, ids shortened.
    private func live(_ json: String) -> MistralSessionUpdate {
        MistralSessionUpdate.decode(params: JSONValue.parse(Data(json.utf8))!)!
    }

    @Test("a live edit's camelCase input lands on Claude Code's keys, with the absolute path")
    func liveEdit() {
        var translation = MistralTranslation()
        let start = translation.translate(.update(live(#"""
        {"sessionId":"s","update":{"toolCallId":"e1","title":"Editing notes.txt","kind":"edit","status":"in_progress","content":[{"path":"notes.txt","oldText":"hello from notes","newText":"hello from bloom","type":"diff"}],"locations":[{"path":"/tmp/w/notes.txt"}],"rawInput":{"filePath":"notes.txt","oldString":"hello from notes","newString":"hello from bloom","replaceAll":false},"_meta":{"tool_name":"edit","effect_kind":"file_edit"},"sessionUpdate":"tool_call"}}
        """#)))
        let use = toolUses(start).first
        #expect(use?.name == "Edit")
        #expect(use?.input["file_path"]?.stringValue == "/tmp/w/notes.txt")
        #expect(use?.input["old_string"]?.stringValue == "hello from notes")
        #expect(use?.input["new_string"]?.stringValue == "hello from bloom")
        let done = translation.translate(.update(live(#"""
        {"sessionId":"s","update":{"toolCallId":"e1","kind":"edit","status":"completed","content":[{"path":"/tmp/w/notes.txt","oldText":"hello from notes","newText":"hello from bloom","type":"diff"},{"content":{"text":"Edited notes.txt","type":"text"},"type":"content"}],"locations":[{"path":"/tmp/w/notes.txt"}],"rawOutput":{"file":"/tmp/w/notes.txt"},"_meta":{"tool_name":"edit","effect_kind":"file_edit"},"sessionUpdate":"tool_call_update"}}
        """#)))
        #expect(toolResults(done).first?.text == "Edited notes.txt")
    }

    @Test("a live read shows the file, and a silent shell call shows its streams, not JSON")
    func liveResults() {
        var translation = MistralTranslation()
        _ = translation.translate(.update(live(#"""
        {"sessionId":"s","update":{"toolCallId":"r1","title":"Reading notes.txt","kind":"read","status":"in_progress","locations":[{"path":"/tmp/w/notes.txt","_meta":{"type":"file"}}],"rawInput":{"filePath":"notes.txt","offset":null,"limit":2000},"_meta":{"tool_name":"read_file","effect_kind":"file_read"},"sessionUpdate":"tool_call"}}
        """#)))
        let read = translation.translate(.update(live(#"""
        {"sessionId":"s","update":{"toolCallId":"r1","kind":"read","status":"completed","content":[{"content":{"text":"Read 1 line from notes.txt","type":"text"},"type":"content"}],"rawOutput":{"filePath":"/tmp/w/notes.txt","content":"hello from notes\n","numLines":1},"_meta":{"tool_name":"read_file","effect_kind":"file_read"},"sessionUpdate":"tool_call_update"}}
        """#)))
        #expect(toolResults(read).first?.text == "hello from notes\n")
        _ = translation.translate(.update(live(#"""
        {"sessionId":"s","update":{"toolCallId":"b1","title":"bash: touch a","kind":"execute","status":"in_progress","rawInput":{"command":"touch a"},"_meta":{"tool_name":"bash","effect_kind":"shell"},"sessionUpdate":"tool_call"}}
        """#)))
        let shell = translation.translate(.update(live(#"""
        {"sessionId":"s","update":{"toolCallId":"b1","kind":"execute","status":"completed","rawOutput":{"stdout":"","stderr":"warned\n","output":"","truncated":false},"_meta":{"tool_name":"bash","effect_kind":"shell"},"sessionUpdate":"tool_call_update"}}
        """#)))
        #expect(toolResults(shell).first?.text == "warned\n")
        let interrupted = translation.translate(.update(live(#"""
        {"sessionId":"s","update":{"toolCallId":"b2","title":"bash: touch b","kind":"execute","status":"in_progress","rawInput":{"command":"touch b"},"_meta":{"tool_name":"bash","effect_kind":"shell"},"sessionUpdate":"tool_call"}}
        """#))) + translation.translate(.update(live(#"""
        {"sessionId":"s","update":{"toolCallId":"b2","kind":"execute","status":"failed","content":[{"content":{"text":"client interrupt","type":"text"},"type":"content"}],"rawOutput":"client interrupt","_meta":{"tool_name":"bash","effect_kind":"shell"},"sessionUpdate":"tool_call_update"}}
        """#)))
        #expect(toolResults(interrupted).first?.isError == true)
        #expect(toolResults(interrupted).first?.text == "client interrupt")
    }

    @Test("usage reaches the result: context from usage_update, output from the prompt reply")
    func usage() {
        var translation = MistralTranslation()
        _ = translation.translate(.update(MistralSessionUpdate.decode(params: .object([
            "sessionId": .string("s"),
            "update": .object([
                "sessionUpdate": .string("usage_update"), "used": .integer(1200), "size": .integer(1_048_576),
            ]),
        ]))!))
        let events = translation.translate(.promptCompleted(MistralPromptResult(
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
    private func request(_ ids: [(String, String)]) -> MistralPermissionRequest {
        MistralPermissionRequest(
            id: .number(1), sessionID: "s",
            toolCall: MistralToolCall.decode(.object([
                "toolCallId": .string("c"), "_meta": .object(["tool_name": .string("bash")]),
            ]), isUpdate: false),
            options: ids.map { MistralPermissionOption(id: $0.0, name: $0.0, kind: $0.1) },
            raw: Data()
        )
    }

    private var plain: MistralPermissionRequest {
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

    @Test("Vibe's account answers are read for display, and the API key never is")
    func accountAnswers() throws {
        let identity = JSONValue.parse(Data(#"{"id":"u","email":"ada@example.com","firstName":"Ada","lastName":"L","organization":{"id":"o","name":"ada"}}"#.utf8))
        let account = JSONValue.parse(Data(#"{"status":"ready","plan":{"kind":"chat","name":"INDIVIDUAL","title":"Pro"},"apiKey":"sk-secret","budget":{"usagePercentage":12.6,"resetAt":"2026-12-23T00:00:00Z","paygEnabled":false}}"#.utf8))
        let decoded = MistralAccount.decode(identity: identity, account: account)
        #expect(decoded.email == "ada@example.com")
        #expect(decoded.plan == "Pro")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        calendar.locale = Locale(identifier: "en_GB")
        #expect(decoded.allowanceSentence(calendar: calendar) == "13% used, resets 23 Dec")
        let details = AgentCatalog.mistralDetails(
            auth: .init(mechanism: "oidc"), version: "3.2.7", apiKeyIsSet: false, account: decoded
        )
        #expect(details.first { $0.label == "Account" }?.value == "ada@example.com")
        #expect(details.first { $0.label == "Plan" }?.value == "Pro")
        #expect(!details.contains { $0.value.contains("sk-secret") })
        #expect(!String(describing: decoded).contains("sk-secret"))
    }

    @Test("the monthly allowance becomes a starred window, the plan a name, and the key is dropped")
    func allowance() throws {
        let account = try #require(JSONValue.parse(Data(#"{"status":"ready","plan":{"kind":"chat","name":"INDIVIDUAL","title":"Pro"},"apiKey":"sk-secret","budget":{"usagePercentage":37.5,"resetAt":"2026-12-23T00:00:00Z","paygEnabled":false}}"#.utf8)))
        let payload = try #require(MistralQuotaSource.payload(account: account))
        #expect(!String(decoding: payload, as: UTF8.self).contains("sk-secret"))
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        let quotas = AgentQuotaAdapters.quotas(fromRateLimitEvent: payload, at: now)
        let monthly = try #require(quotas.first)
        #expect(quotas.count == 1)
        #expect(monthly.provider == .mistral)
        #expect(monthly.window.key == "monthly")
        #expect(monthly.measure.fraction == 0.375)
        #expect(monthly.resetsAt == ISO8601DateFormatter().date(from: "2026-12-23T00:00:00Z"))
        #expect(AgentAccountReader.account(from: payload, at: now)?.plan == "Pro")
        #expect(AgentAccountReader.account(from: payload, at: now)?.provider == .mistral)
        #expect(UsageCatalogue.isPinnedByDefault(UsageMetricID("mistral/monthly")))
        #expect(AgentKind.mistral.publishesUsage)
        // Another provider's answer is not read as Mistral's, and Mistral's not as theirs.
        #expect(CodexQuotaAdapter.quotas(from: JSONValue.parse(payload)!, at: now).isEmpty)
    }

    @Test("a home that is not signed in is never asked, so nothing is started")
    func signedOutHomeIsSkipped() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("vibe-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        let box = ProcessBox()
        let source = MistralQuotaSource(environment: ["VIBE_HOME": home], makeClient: { configuration in
            MistralClient(configuration: configuration, makeProcess: box.factory)
        })
        #expect(await source.read() == nil)
        #expect(box.processes.isEmpty)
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
