import Foundation

/// One ACP event Bloom cares about, decoded from `vibe-acp`.
///
/// The update, permission and prompt shapes are Grok's types, reused as they are: they are ACP's
/// shapes and not Grok's, and reusing them rather than renaming them leaves the upstream Grok
/// files untouched, which is what keeps this fork rebasing cleanly. What is Vibe's own is the
/// session, because Vibe announces its models and modes on `session/new` as ACP `configOptions`
/// where Grok puts them in `initialize`'s `_meta`. See docs/MISTRAL.md.
public enum MistralEvent: Sendable, Hashable {
    case sessionReady(MistralSession)
    case update(GrokSessionUpdate)
    case permission(GrokPermissionRequest)
    case promptCompleted(GrokPromptResult)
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
