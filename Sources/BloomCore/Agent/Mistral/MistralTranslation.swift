import Foundation

/// Turns Vibe's ACP updates into the vocabulary Bloom already stores and draws.
///
/// The same arrangement as `GrokTranslation`, and for its reason: a Mistral chat is a chat, so
/// the protocol is decoded honestly and poured into `AgentEvent`, with stored rows written in
/// Claude Code's stream-json shape so they come back from the store the way they were drawn live.
/// The original ACP tool call travels under `itemKey` inside the input, so nothing is lost.
///
/// It is a copy rather than a share because the two differ in the parts that matter: Vibe names
/// its tools in `_meta.tool_name` rather than `toolName`, its MCP tools are `<server>_<tool>`,
/// and the prompt reply carries the turn's token counts.
public struct MistralTranslation: Sendable {
    public struct Context: Sendable, Hashable {
        public var model: String
        public var cwd: String
        public var permissionMode: String
        public var version: String

        public init(model: String = "", cwd: String = "", permissionMode: String = "", version: String = "") {
            self.model = model
            self.cwd = cwd
            self.permissionMode = permissionMode
            self.version = version
        }
    }

    public var context: Context
    public private(set) var usage = AgentUsage()
    public private(set) var sessionID = ""

    private var text = ""
    private var thought = ""
    private var tools: [String: MistralToolCall] = [:]
    private var textMessageID = ""
    private var thoughtMessageID = ""

    public init(context: Context = Context()) {
        self.context = context
    }

    /// The key the raw ACP tool call is carried under, and the marker that says a row is Vibe's.
    public static let itemKey = "mistralItem"

    /// Vibe's tool, in the name Bloom's presenters already switch on.
    ///
    /// `_meta.tool_name` first, which is Vibe's own name. Then `_meta.effect_kind`, Vibe's
    /// classification of what the call does, so a tool renamed in a later release still draws as
    /// the kind of thing it is. An unmapped name is kept, so a new tool still has a fallback row.
    public static func toolName(for call: MistralToolCall) -> String {
        let meta = call.json["_meta"] ?? .null
        let name = meta["tool_name"]?.stringValue ?? call.toolName
        switch name {
        case "read_file": return "Read"
        case "write_file": return "Write"
        case "edit": return "Edit"
        case "bash": return "Bash"
        case "grep": return "Grep"
        case "web_search": return "WebSearch"
        case "web_fetch": return "WebFetch"
        case "todo": return "TodoWrite"
        case "task": return "Task"
        default: break
        }
        if let bridged = bridgeToolName(name) { return bridged }
        switch meta["effect_kind"]?.stringValue {
        case "file_read": return "Read"
        case "file_write": return "Write"
        case "file_edit": return "Edit"
        case "shell": return "Bash"
        case "file_search": return "Grep"
        case "web_search": return "WebSearch"
        case "web_fetch": return "WebFetch"
        case "todo": return "TodoWrite"
        case "subagent": return "Task"
        default: break
        }
        if !name.isEmpty { return name }
        return call.title.isEmpty ? "Mistral.\(call.kind.isEmpty ? "tool" : call.kind)" : call.title
    }

    private static let fileTools: Set<String> = ["Read", "Write", "Edit"]

    private static let snakeCaseKeys = [
        ("filePath", "file_path"), ("oldString", "old_string"), ("newString", "new_string"),
        ("replaceAll", "replace_all"), ("maxMatches", "max_matches"),
    ]

    /// Vibe's tool content mixes text with `diff` blocks, which `MistralToolCall.contentText`
    /// flattens to the diff's path. The diff is already in the input, so only the text is kept as the result.
    static func textContent(_ call: MistralToolCall) -> MistralToolCall {
        guard let items = call.json["content"]?.arrayValue else { return call }
        let text = items.compactMap { $0["content"]?["text"]?.stringValue ?? $0["text"]?.stringValue }
            .joined(separator: "\n")
        return MistralToolCall(
            id: call.id, title: call.title, kind: call.kind, status: call.status, toolName: call.toolName,
            rawInput: call.rawInput, rawOutput: call.rawOutput, contentText: text, path: call.path, json: call.json
        )
    }

    /// Vibe names an MCP tool `<server>_<tool>`, and Bloom's own bridge is recognised everywhere
    /// by Claude Code's `mcp__<server>__<tool>`. Only the bridge is renamed: another server's name
    /// cannot be split reliably, because a server name may itself hold an underscore.
    static func bridgeToolName(_ name: String) -> String? {
        let prefix = BridgeRegistration.serverName + "_"
        guard name.hasPrefix(prefix), name.count > prefix.count else { return nil }
        return "mcp__\(BridgeRegistration.serverName)__\(name.dropFirst(prefix.count))"
    }

    /// Vibe's input in the keys Bloom's presenters read, which are Claude Code's.
    ///
    /// **The wire is camelCase.** Vibe's effect models are snake_case in its source and are dumped
    /// by alias, so an edit arrives as `{"filePath", "oldString", "newString", "replaceAll"}`
    /// (measured against 3.2.7); read off the source alone this looked like Claude Code's keys
    /// already. `filePath` is the path as the model wrote it, often relative, so the absolute one
    /// Vibe puts in `locations` wins for a file tool. Only a file tool gets `file_path`, because
    /// Vibe also puts a search's directory and a fetch's address in `locations`. A subagent's task
    /// is lifted onto `prompt`, which Bloom's Task presenter reads.
    public static func input(for call: MistralToolCall) -> JSONValue {
        var members = call.rawInput.objectValue ?? [:]
        for (camel, snake) in snakeCaseKeys where members[snake] == nil {
            if let value = members[camel] { members[snake] = value }
        }
        if fileTools.contains(toolName(for: call)), call.path.hasPrefix("/") {
            members["file_path"] = .string(call.path)
        } else if members["file_path"] == nil, !call.path.isEmpty, fileTools.contains(toolName(for: call)) {
            members["file_path"] = .string(call.path)
        }
        if members["prompt"] == nil, let task = members["task"] {
            members["prompt"] = task
            if members["subagent_type"] == nil, let agent = members["agent"] {
                members["subagent_type"] = agent
            }
        }
        members[itemKey] = call.json
        return .object(members)
    }

    // MARK: - Translating

    public mutating func translate(_ event: MistralEvent) -> [AgentEvent] {
        switch event {
        case .sessionReady(let session):
            sessionID = session.id
            if !session.currentModelID.isEmpty { context.model = session.currentModelID }
            return [.initialized(AgentInit(
                sessionID: session.id,
                cwd: context.cwd,
                model: context.model,
                permissionMode: context.permissionMode,
                agentKind: .mistral,
                version: context.version,
                raw: Self.initLine(sessionID: session.id, context: context)
            ))]

        case .update(let update):
            if !update.sessionID.isEmpty { sessionID = update.sessionID }
            return updateEvents(update)

        case .promptCompleted(let result):
            if !result.sessionID.isEmpty { sessionID = result.sessionID }
            if let output = result.raw["usage"]?["outputTokens"]?.intValue { usage.outputTokens = output }
            if let cached = result.raw["usage"]?["cachedReadTokens"]?.intValue { usage.cacheReadTokens = cached }
            var events = flushOpenBlocks()
            events.append(.result(self.result(for: result)))
            tools.removeAll()
            return events

        case .closed(let reason):
            return finishInterruptedTurn()
                + [.error(AgentError(message: reason, raw: Self.errorLine(message: reason)))]

        case .permission, .unknown:
            return []
        }
    }

    /// The call a permission request is about, completed from what the turn already announced.
    ///
    /// Vibe's request for one of the session's own calls carries the id and nothing else ("Sub-agent
    /// tool calls are not streamed to the client, so the request carries the call"): the name, the
    /// input and the title came on the `tool_call` update before it. A subagent's call carries all
    /// of it and has no earlier update, so what the request says wins wherever it says something.
    public func call(answering request: MistralPermissionRequest) -> MistralToolCall {
        merged(request.toolCall, onto: tools[request.toolCall.id])
    }

    /// An interrupted turn might never send its completion. Keep its partial answer in its own
    /// row before another prompt arrives, and discard tool state belonging to that turn.
    public mutating func finishInterruptedTurn() -> [AgentEvent] {
        let events = flushOpenBlocks()
        tools.removeAll()
        return events
    }

    private mutating func updateEvents(_ update: MistralSessionUpdate) -> [AgentEvent] {
        switch update.kind {
        case .text(let chunk):
            guard !chunk.isEmpty else { return [] }
            var events = flushThought()
            if text.isEmpty { textMessageID = UUID().uuidString }
            text += chunk
            events.append(.streamDelta(.text(chunk)))
            return events

        case .thought(let chunk):
            guard !chunk.isEmpty else { return [] }
            if thought.isEmpty { thoughtMessageID = UUID().uuidString }
            thought += chunk
            return [.streamDelta(.thinking(chunk))]

        case .toolCall(let incoming):
            let call = Self.textContent(incoming)
            var events = flushOpenBlocks()
            tools[call.id] = merged(call, onto: tools[call.id])
            let stored = tools[call.id] ?? call
            let input = Self.input(for: stored)
            let name = Self.toolName(for: stored)
            let block = JSONValue.object([
                "type": .string("tool_use"),
                "id": .string(stored.id),
                "name": .string(name),
                "input": input,
            ])
            events.append(.toolUse(AgentToolUse(
                id: stored.id,
                name: name,
                input: input,
                raw: Self.assistantLine(
                    blocks: [block], messageID: stored.id, model: context.model,
                    usage: usage, sessionID: sessionID
                ),
                messageID: stored.id,
                sessionID: sessionID
            )))
            if stored.isFinished {
                events.append(contentsOf: toolResult(for: stored))
            }
            return events

        case .toolCallUpdate(let incoming):
            let call = Self.textContent(incoming)
            let stored = merged(call, onto: tools[call.id])
            tools[call.id] = stored
            guard stored.isFinished else { return [] }
            return toolResult(for: stored)

        case .usage(let used, let size):
            // `used` is the context in use, which is what the gauge reads off `inputTokens`, the
            // same arrangement `GrokTranslation` makes. `size` is the window.
            usage.inputTokens = used
            if size > 0 { usage.contextTokens = size }
            return []

        case .other:
            return []
        }
    }

    private mutating func flushOpenBlocks() -> [AgentEvent] {
        flushThought() + flushText()
    }

    private mutating func flushText() -> [AgentEvent] {
        let finished = text
        text = ""
        guard !finished.isEmpty else { return [] }
        let messageID = textMessageID
        textMessageID = ""
        return [.assistantText(AgentTextBlock(
            text: finished,
            raw: Self.assistantLine(
                blocks: [.object(["type": .string("text"), "text": .string(finished)])],
                messageID: messageID, model: context.model, usage: usage, sessionID: sessionID
            ),
            messageID: messageID,
            model: context.model,
            usage: usage,
            sessionID: sessionID
        ))]
    }

    private mutating func flushThought() -> [AgentEvent] {
        let finished = thought
        thought = ""
        guard !finished.isEmpty else { return [] }
        let messageID = thoughtMessageID
        thoughtMessageID = ""
        return [.thinking(AgentTextBlock(
            text: finished,
            raw: Self.assistantLine(
                blocks: [.object(["type": .string("thinking"), "thinking": .string(finished)])],
                messageID: messageID, model: context.model, usage: usage, sessionID: sessionID
            ),
            messageID: messageID,
            model: context.model,
            usage: usage,
            sessionID: sessionID
        ))]
    }

    /// A tool's result. Vibe streams a shell call's output as appended `content` text, so the
    /// whole of it is in `contentText` by the time the call finishes; `rawOutput` is the fallback
    /// for a tool that only reports a value.
    private func toolResult(for call: MistralToolCall) -> [AgentEvent] {
        let text = Self.resultText(for: call)
        let display = text == "null" ? "" : text
        let refused = call.status == "cancelled"
        return [.toolResult(AgentToolResult(
            toolUseID: call.id,
            text: display,
            isError: call.isError,
            refusal: refused ? .denied : nil,
            raw: Self.toolResultLine(
                toolUseID: call.id,
                text: display,
                isError: call.isError,
                refusalKind: refused ? "user-rejected" : nil,
                sessionID: sessionID
            ),
            sessionID: sessionID
        ))]
    }

    /// What a finished call shows. A read shows the file it read (Vibe's own text is only "Read 1
    /// line from notes.txt"); a shell call shows its streamed output, or, when it printed while
    /// nothing was streaming, the `stdout` and `stderr` of its `rawOutput` rather than that object
    /// as JSON. Anything else shows Vibe's text, then the raw output.
    static func resultText(for call: MistralToolCall) -> String {
        let output = call.rawOutput
        if toolName(for: call) == "Read", let content = output["content"]?.stringValue { return content }
        if !call.contentText.isEmpty { return call.contentText }
        if output["stdout"] != nil || output["stderr"] != nil {
            let streams = [output["stdout"]?.stringValue ?? "", output["stderr"]?.stringValue ?? ""]
            return streams.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return output.stringValue ?? output.prettyPrinted
    }

    /// Vibe sends every progress update as a delta. Its own comment on the wire is "The client
    /// only appends to what it holds", so `content` is appended, never replaced: a shell call's
    /// output arrives in pieces and a replacement would keep only the last of them. Fields an
    /// update leaves out keep what the call already had.
    private func merged(_ incoming: MistralToolCall, onto existing: MistralToolCall?) -> MistralToolCall {
        guard let existing else { return incoming }
        let before = existing.contentText
        let added = incoming.contentText
        let content = added.isEmpty ? before
            : before.isEmpty ? added
            // A running call streams raw output, newlines and all. A finished one adds a block.
            : incoming.status == "in_progress" || before.hasSuffix("\n") ? before + added
            : before + "\n" + added
        return MistralToolCall(
            id: incoming.id.isEmpty ? existing.id : incoming.id,
            title: incoming.title.isEmpty ? existing.title : incoming.title,
            kind: incoming.kind.isEmpty ? existing.kind : incoming.kind,
            status: incoming.status.isEmpty ? existing.status : incoming.status,
            toolName: incoming.toolName.isEmpty ? existing.toolName : incoming.toolName,
            rawInput: incoming.rawInput.objectValue?.isEmpty == false ? incoming.rawInput : existing.rawInput,
            rawOutput: incoming.rawOutput.isNull ? existing.rawOutput : incoming.rawOutput,
            contentText: content,
            path: incoming.path.isEmpty ? existing.path : incoming.path,
            json: Self.mergedJSON(incoming.json, onto: existing.json)
        )
    }

    /// `_meta` carries the tool's name and only some updates repeat it, so the stored object
    /// keeps every key it has seen and takes the newest value of each.
    private static func mergedJSON(_ incoming: JSONValue, onto existing: JSONValue) -> JSONValue {
        guard var members = existing.objectValue, let newer = incoming.objectValue else { return incoming }
        for (key, value) in newer where !value.isNull { members[key] = value }
        return .object(members)
    }

    private func result(for prompt: MistralPromptResult) -> AgentResult {
        let summary = prompt.isError ? prompt.raw["message"]?.stringValue ?? "" : ""
        let subtype = prompt.wasCancelled ? "error_during_execution"
            : prompt.isError ? prompt.stopReason
            : "success"
        return AgentResult(
            usage: usage,
            summary: summary,
            isError: prompt.isError,
            subtype: subtype,
            durationMS: 0,
            numTurns: 1,
            stopReason: prompt.stopReason,
            raw: Self.resultLine(
                subtype: subtype,
                isError: prompt.isError,
                summary: summary,
                durationMS: 0,
                usage: usage,
                model: context.model,
                sessionID: sessionID
            ),
            sessionID: sessionID
        )
    }

    // MARK: - Envelopes

    static func assistantLine(
        blocks: [JSONValue],
        messageID: String,
        model: String,
        usage: AgentUsage,
        sessionID: String
    ) -> Data {
        line(.object([
            "type": .string("assistant"),
            "session_id": .string(sessionID),
            "message": .object([
                "id": .string(messageID),
                "model": .string(model),
                "role": .string("assistant"),
                "content": .array(blocks),
                "usage": encode(usage),
            ]),
        ]))
    }

    static func toolResultLine(
        toolUseID: String,
        text: String,
        isError: Bool,
        refusalKind: String?,
        sessionID: String
    ) -> Data {
        var members: [String: JSONValue] = [
            "type": .string("user"),
            "session_id": .string(sessionID),
            "message": .object([
                "role": .string("user"),
                "content": .array([.object([
                    "type": .string("tool_result"),
                    "tool_use_id": .string(toolUseID),
                    "content": .string(text),
                    "is_error": .bool(isError),
                ])]),
            ]),
        ]
        if let refusalKind {
            members["tool_result_meta"] = .array([.object([
                "id": .string(toolUseID),
                "non_execution_kind": .string(refusalKind),
            ])])
        }
        return line(.object(members))
    }

    static func resultLine(
        subtype: String,
        isError: Bool,
        summary: String,
        durationMS: Int,
        usage: AgentUsage,
        model: String,
        sessionID: String
    ) -> Data {
        var result: [String: JSONValue] = [
            "type": .string("result"),
            "subtype": .string(subtype),
            "is_error": .bool(isError),
            "result": .string(summary),
            "duration_ms": .integer(durationMS),
            "num_turns": .integer(1),
            "session_id": .string(sessionID),
            "usage": encode(usage),
        ]
        if usage.contextTokens > 0 {
            result["modelUsage"] = .object([
                model: .object(["contextWindow": .integer(usage.contextTokens)]),
            ])
        }
        return line(.object(result))
    }

    static func initLine(sessionID: String, context: Context) -> Data {
        line(.object([
            "type": .string("system"),
            "subtype": .string("init"),
            "session_id": .string(sessionID),
            "cwd": .string(context.cwd),
            "model": .string(context.model),
            "permissionMode": .string(context.permissionMode),
            "agent_kind": .string(AgentKind.mistral.rawValue),
        ]))
    }

    static func errorLine(message: String) -> Data {
        line(.object([
            "type": .string("error"),
            "subtype": .string("mistral"),
            "stderr": .string(message),
        ]))
    }

    static func encode(_ usage: AgentUsage) -> JSONValue {
        .object([
            "input_tokens": .integer(usage.inputTokens),
            "output_tokens": .integer(usage.outputTokens),
            "cache_read_input_tokens": .integer(usage.cacheReadTokens),
            "cache_creation_input_tokens": .integer(usage.cacheCreationTokens),
            "output_tokens_details": .object(["thinking_tokens": .integer(usage.thinkingTokens)]),
        ])
    }

    static func line(_ json: JSONValue) -> Data {
        Data(json.compactJSON.utf8)
    }
}
