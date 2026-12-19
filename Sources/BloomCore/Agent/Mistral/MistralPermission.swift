import Foundation

/// Vibe's `session/request_permission`, in the vocabulary Bloom's permission prompt already speaks.
///
/// **Matched on `optionId`, not on `kind`.** ACP's kinds are meant to tell options apart, but Vibe
/// gives two of its options the same kind, `allow_always`, and they mean very different things:
/// `allow_always` approves the tool for the rest of this session, `allow_always_permanent` writes
/// an approval into the user's own Vibe configuration. With paths involved they split again into
/// `allow_session_exact`, `allow_session_directory_recursive`, `allow_permanent_exact` and
/// `allow_permanent_directory_recursive`. Bloom keeps its own session and project grants, so it
/// only ever sends a session option, and a permanent one is never chosen on the owner's behalf.
public enum MistralPermission {
    /// The options that approve for the rest of this Vibe session, narrowest first.
    static let sessionOptionIDs = ["allow_always", "allow_session_exact", "allow_session_directory_recursive"]

    public static func requestID(_ id: MistralRequestID, sessionID: String, connectionID: UUID) -> String {
        // RPC ids restart at one when the same session resumes in a new process.
        "mistral:\(connectionID.uuidString):\(sessionID):\(id.jsonLiteral)"
    }

    /// - Parameter call: the request's tool call completed from the turn's earlier `tool_call`
    ///   update. See `MistralTranslation.call(answering:)`.
    public static func ask(
        for request: MistralPermissionRequest,
        call: MistralToolCall? = nil,
        connectionID: UUID = UUID()
    ) -> PermissionAsk {
        let call = call ?? request.toolCall
        let name = MistralTranslation.toolName(for: call)
        let input = MistralTranslation.input(for: call)
        let allowsSession = request.options.contains { sessionOptionIDs.contains($0.id) }
        let title = call.title.isEmpty ? name : call.title
        let ask = PermissionAsk(
            requestID: requestID(request.id, sessionID: request.sessionID, connectionID: connectionID),
            toolName: name,
            displayName: title,
            toolUseID: call.id,
            input: input,
            summary: title,
            reason: "",
            reasonType: "permissionPromptTool",
            blockedPath: call.path.isEmpty ? nil : call.path,
            suggestions: allowsSession ? [PermissionSuggestion(
                type: "addRules",
                behavior: "allow",
                destination: PermissionDestination.session.rawValue,
                rules: [PermissionRule(toolName: name, ruleContent: ruleContent(for: input, path: call.path))],
                raw: .object([:])
            )] : [],
            suppressesAlwaysAllow: !allowsSession,
            raw: Data()
        )
        return ask.with(raw: envelope(for: ask))
    }

    public static func envelope(for ask: PermissionAsk) -> Data {
        let json = JSONValue.object(omittingNil: [
            "type": .string("control_request"),
            "request_id": .string(ask.requestID),
            "agent_kind": .string(AgentKind.mistral.rawValue),
            "request": .object(omittingNil: [
                "subtype": .string("can_use_tool"),
                "tool_name": .string(ask.toolName),
                "display_name": ask.displayName.isEmpty ? nil : .string(ask.displayName),
                "tool_use_id": .string(ask.toolUseID),
                "input": ask.input,
                "description": .string(ask.summary),
                "decision_reason_type": .string(ask.reasonType),
                "blocked_path": ask.blockedPath.map(JSONValue.string),
                "suppress_always_allow_rule": .bool(ask.suppressesAlwaysAllow),
                "permission_suggestions": .array(ask.suggestions.map { suggestion in
                    .object([
                        "type": .string(suggestion.type),
                        "behavior": .string(suggestion.behavior),
                        "destination": .string(suggestion.destination),
                        "rules": .array(suggestion.rules.map { rule in
                            .object(omittingNil: [
                                "toolName": .string(rule.toolName),
                                "ruleContent": rule.ruleContent.map(JSONValue.string),
                            ])
                        }),
                    ])
                }),
            ]),
        ])
        return Data(json.compactJSON.utf8)
    }

    /// The option Bloom sends back for this decision, or nil when Vibe did not offer one that
    /// means it. A missing option is answered as cancelled, which Vibe treats as a deny, rather
    /// than as a guessed allow: inventing an `optionId` is how a deny becomes an allow.
    ///
    /// Vibe has no `reject_always`, so a deny that ends the turn is the same `reject_once` as one
    /// that does not. What ends the turn is `MistralRunner.answer` stopping it, not the answer.
    public static func optionID(for decision: PermissionDecision, in request: MistralPermissionRequest, call: MistralToolCall? = nil) -> String? {
        let offered = Set(request.options.map(\.id))
        let wanted: [String]
        switch decision {
        // Vibe would remember the whole tool for the session, which is every batch there could
        // be. What was granted is kept by Bloom, command by command. See `BrowserBatchPermission`.
        case .allow where BrowserBatchPermission.isBatch(MistralTranslation.toolName(for: call ?? request.toolCall)):
            wanted = ["allow_once"]
        case .allow(.once), .answer, .approvePlan:
            wanted = ["allow_once"]
        case .allow(.session), .allow(.project):
            wanted = sessionOptionIDs + ["allow_once"]
        case .deny:
            wanted = ["reject_once"]
        }
        return wanted.first(where: offered.contains)
    }

    public static func selectedResult(optionID: String) -> JSONValue {
        .object([
            "outcome": .object([
                "outcome": .string("selected"),
                "optionId": .string(optionID),
            ]),
        ])
    }

    /// Vibe files a cancelled outcome as a deny with no message to the model.
    public static let cancelledResult = JSONValue.object([
        "outcome": .object(["outcome": .string("cancelled")]),
    ])

    private static func ruleContent(for input: JSONValue, path: String) -> String? {
        if let command = input["command"]?.stringValue, !command.isEmpty { return command }
        if let file = input["file_path"]?.stringValue, !file.isEmpty { return file }
        if !path.isEmpty { return path }
        return nil
    }
}
