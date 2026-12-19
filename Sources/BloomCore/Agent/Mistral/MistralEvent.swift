import Foundation

/// One ACP event Bloom cares about, decoded from `vibe-acp`, and the shapes it is decoded into.
///
/// Vibe's own types rather than a share with Grok's ACP backend, because the two agents fill the
/// same ACP frames differently: Vibe names a tool in `_meta.tool_name`, writes its inputs in
/// camelCase, streams a call's output as deltas to be appended, and offers permission options
/// that share a kind and differ by id. It announces its models and modes on `session/new` as
/// ACP `configOptions`, where Grok puts them in `initialize`. See docs/MISTRAL.md.
public enum MistralEvent: Sendable, Hashable {
    case sessionReady(MistralSession)
    case update(MistralSessionUpdate)
    case permission(MistralPermissionRequest)
    case promptCompleted(MistralPromptResult)
    case closed(reason: String)
    case unknown(method: String, raw: Data)
}

/// What `session/new` and `session/resume` answer: the session, the model list with each model's
/// thinking levels, and the approval policies the session can be put in.
public struct MistralSession: Sendable, Hashable {
    public let id: String
    public let models: [MistralModel]
    public let currentModelID: String
    public let currentThinking: String
    public let modeIDs: [String]
    public let currentModeID: String

    public init(
        id: String,
        models: [MistralModel] = [],
        currentModelID: String = "",
        currentThinking: String = "",
        modeIDs: [String] = [],
        currentModeID: String = ""
    ) {
        self.id = id
        self.models = models
        self.currentModelID = currentModelID
        self.currentThinking = currentThinking
        self.modeIDs = modeIDs
        self.currentModeID = currentModeID
    }

    /// `session/resume` carries no `sessionId`, so the caller supplies the one it asked for.
    public static func decode(_ json: JSONValue, sessionID fallback: String? = nil) -> MistralSession? {
        let id = json["sessionId"]?.stringValue ?? fallback
        guard let id, !id.isEmpty else { return nil }
        let options = json["configOptions"]?.arrayValue ?? []
        let model = options.first { $0["id"]?.stringValue == "model" }
        let thinking = options.first { $0["id"]?.stringValue == "thinking" }
        let currentModelID = model?["currentValue"]?.stringValue ?? ""
        let currentThinking = thinking?["currentValue"]?.stringValue ?? ""
        let modes = json["modes"]?["availableModes"]?.arrayValue ?? []
        return MistralSession(
            id: id,
            models: MistralModel.decodeList(
                model, currentModelID: currentModelID, currentThinking: currentThinking
            ),
            currentModelID: currentModelID,
            currentThinking: currentThinking,
            modeIDs: modes.compactMap { $0["id"]?.stringValue },
            currentModeID: json["modes"]?["currentModeId"]?.stringValue ?? ""
        )
    }
}

/// Vibe's approval policies, named as `availableModes` names them.
///
/// Bloom's rows land on these rather than on a vocabulary of Bloom's own, and the one with no
/// counterpart, Plan, lands on `ask` because Vibe 3.2.7 does exactly that to a config that still
/// names the plan mode it removed: "ask runs no tool without approval, so the fallback grants no
/// permission the user did not have". `smart-approve` sits behind a rollout flag and a mode not in
/// `availableModes` is ignored without an error, so Auto falls back to `ask` rather than leaving
/// the session in whatever it started in.
public enum MistralMode {
    public static let ask = "ask"
    public static let acceptEdits = "accept-edits"
    public static let smartApprove = "smart-approve"
    public static let autoApprove = "auto-approve"

    public static func id(for mode: PermissionMode, available: [String]) -> String {
        let wanted = switch mode {
        case .auto, .autoReview: smartApprove
        case .acceptEdits: acceptEdits
        case .bypassPermissions: autoApprove
        case .plan: ask
        }
        if available.isEmpty || available.contains(wanted) { return wanted }
        return ask
    }
}

public struct MistralSessionUpdate: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case text(String)
        case thought(String)
        case toolCall(MistralToolCall)
        case toolCallUpdate(MistralToolCall)
        case usage(used: Int, size: Int)
        case other(String)
    }

    public let sessionID: String
    public let kind: Kind
    public let raw: JSONValue

    public static func decode(params: JSONValue) -> MistralSessionUpdate? {
        let update = params["update"] ?? params
        guard let type = update["sessionUpdate"]?.stringValue else { return nil }
        let sessionID = params["sessionId"]?.stringValue ?? ""
        let kind: Kind
        switch type {
        case "agent_message_chunk":
            kind = .text(Self.contentText(update["content"]))
        case "agent_thought_chunk":
            kind = .thought(Self.contentText(update["content"]))
        case "tool_call":
            kind = .toolCall(MistralToolCall.decode(update, isUpdate: false))
        case "tool_call_update":
            kind = .toolCallUpdate(MistralToolCall.decode(update, isUpdate: true))
        case "usage_update":
            kind = .usage(
                used: update["used"]?.intValue ?? 0,
                size: update["size"]?.intValue ?? 0
            )
        default:
            kind = .other(type)
        }
        return MistralSessionUpdate(sessionID: sessionID, kind: kind, raw: update)
    }

    /// ACP content is `{ "type": "text", "text": "..." }` on chunks. A bare string is accepted
    /// because a future framing might flatten it and a missing sentence is worse than a loose one.
    static func contentText(_ json: JSONValue?) -> String {
        json?["text"]?.stringValue ?? json?.stringValue ?? ""
    }
}

public struct MistralToolCall: Sendable, Hashable {
    public let id: String
    public let title: String
    public let kind: String
    public let status: String
    public let toolName: String
    public let rawInput: JSONValue
    public let rawOutput: JSONValue
    public let contentText: String
    public let path: String
    public let json: JSONValue

    public static func decode(_ json: JSONValue, isUpdate: Bool) -> MistralToolCall {
        let locations = json["locations"]?.arrayValue ?? []
        let path = json["rawInput"]?["path"]?.stringValue
            ?? json["rawInput"]?["file_path"]?.stringValue
            ?? locations.first?["path"]?.stringValue
            ?? ""
        return MistralToolCall(
            id: json["toolCallId"]?.stringValue ?? "",
            title: json["title"]?.stringValue ?? "",
            kind: json["kind"]?.stringValue ?? "",
            status: json["status"]?.stringValue ?? (isUpdate ? "" : "pending"),
            toolName: json["toolName"]?.stringValue ?? "",
            rawInput: json["rawInput"] ?? .object([:]),
            rawOutput: json["rawOutput"] ?? .null,
            contentText: contentText(json["content"]),
            path: path,
            json: json
        )
    }

    /// Tool content is an array of `{ type, content }` / `{ type, path }` blocks. Flattened to
    /// one string so a result row has something to show without Bloom having to understand every
    /// ACP content kind.
    static func contentText(_ json: JSONValue?) -> String {
        guard let items = json?.arrayValue else {
            return json?["text"]?.stringValue ?? json?.stringValue ?? ""
        }
        return items.compactMap { item in
            if let text = item["content"]?["text"]?.stringValue { return text }
            if let text = item["text"]?.stringValue { return text }
            if item["type"]?.stringValue == "diff", let path = item["path"]?.stringValue {
                return path
            }
            return nil
        }.joined(separator: "\n")
    }

    public var isFinished: Bool {
        status == "completed" || status == "failed" || status == "cancelled"
    }

    public var isError: Bool {
        status == "failed" || status == "cancelled"
    }
}

public struct MistralPromptResult: Sendable, Hashable {
    public let requestID: MistralRequestID
    public let sessionID: String
    public let stopReason: String
    public let raw: JSONValue

    public init(
        requestID: MistralRequestID,
        sessionID: String,
        stopReason: String,
        raw: JSONValue
    ) {
        self.requestID = requestID
        self.sessionID = sessionID
        self.stopReason = stopReason
        self.raw = raw
    }

    public var wasCancelled: Bool { stopReason == "cancelled" }
    public var isError: Bool {
        stopReason == "refusal" || stopReason == "max_tokens" || stopReason == "max_turn_requests"
    }
}

public struct MistralPermissionOption: Sendable, Hashable {
    public let id: String
    public let name: String
    public let kind: String

    public static func decode(_ json: JSONValue) -> MistralPermissionOption? {
        guard let id = json["optionId"]?.stringValue, !id.isEmpty else { return nil }
        return MistralPermissionOption(
            id: id,
            name: json["name"]?.stringValue ?? id,
            kind: json["kind"]?.stringValue ?? ""
        )
    }

    public var isAllow: Bool { kind.hasPrefix("allow") }
    public var isAlways: Bool { kind == "allow_always" || kind == "reject_always" }
}

public struct MistralPermissionRequest: Sendable, Hashable {
    public let id: MistralRequestID
    public let sessionID: String
    public let toolCall: MistralToolCall
    public let options: [MistralPermissionOption]
    public let raw: Data

    public static func decode(_ request: MistralServerRequest) -> MistralPermissionRequest? {
        guard request.method == "session/request_permission" else { return nil }
        let toolJSON = request.params["toolCall"] ?? .object([:])
        let options = (request.params["options"]?.arrayValue ?? []).compactMap(MistralPermissionOption.decode)
        return MistralPermissionRequest(
            id: request.id,
            sessionID: request.params["sessionId"]?.stringValue ?? "",
            toolCall: MistralToolCall.decode(toolJSON, isUpdate: false),
            options: options,
            raw: request.raw
        )
    }
}
