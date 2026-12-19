import Foundation

/// The permission rows in Mistral Vibe's own words, for the reason `PermissionVocabulary` gives:
/// somebody who has used Vibe should recognise the menu.
///
/// The names are Vibe 3.2.7's approval policies (`ask`, `accept-edits`, `smart-approve`,
/// `auto-approve`), from `vibe/core/agents/models.py`, in sentence case. Each row is the policy
/// `MistralMode.id(for:available:)` sends, so the label says what the wire does. Plan is labelled
/// Ask because Ask is what it sends; Vibe removed its own plan mode and sends a config that still
/// names it to Ask for the same reason.
extension PermissionMode {
    var mistralLabel: String {
        switch self {
        case .auto, .autoReview: "Smart approve"
        case .acceptEdits: "Accept edits"
        case .bypassPermissions: "Auto approve"
        case .plan: "Ask"
        }
    }

    /// The first sentence is Vibe's own description of the policy where it has one.
    var mistralSummary: String {
        switch self {
        case .auto, .autoReview:
            "Classifies each tool call and runs the safe ones, asking only about the risky ones."
        case .acceptEdits: "File edits run without a prompt. Other calls still ask."
        case .bypassPermissions: "Auto-approves all tool executions."
        case .plan: "Every call that changes something waits for your approval."
        }
    }
}
