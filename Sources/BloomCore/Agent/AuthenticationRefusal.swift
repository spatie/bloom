import Foundation

/// Why a turn that could not authenticate failed, and so whether signing in would help.
///
/// The `result` line cannot say so: Claude Code 2.1.333 closed one with `terminal_reason`
/// `api_error` and `api_error_status` null, the same as a dropped connection, so Bloom told its
/// reader to ask again at once and the next turn failed the same way. The token is on the
/// assistant message the CLI writes just before it, as `error: "authentication_failed"`.
public enum AuthenticationRefusal: Sendable, Hashable {
    /// The account's own login is missing, expired or revoked.
    case signedOut
    /// A credential in the environment, which the CLI prefers to any login: 2.1.351 gives the same
    /// token for a bad one, and signing in would leave it in place.
    case environmentCredential(variable: String)

    static let errorToken = "authentication_failed"

    static let credentialVariables = ["ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN"]

    /// Which of the two a chat run by `owner` met, from the environment Bloom launches agents with.
    /// An owner not known yet reads as the CLI's own login.
    public static func of(owner: QuotaOwner?, environment: [String: String]) -> AuthenticationRefusal {
        // Only whether there is a home decides which variables are dropped, so the id stands in for it.
        let homeStandIn: String? = if case .profile(let id)? = owner { id.rawValue } else { nil }
        let launched = AgentAccountEnvironment.applying(kind: .claudeCode, home: homeStandIn, to: environment)
        let variable = credentialVariables.first { launched[$0]?.isEmpty == false }
        return variable.map(AuthenticationRefusal.environmentCredential) ?? .signedOut
    }

    /// Whether the turn closed by a failed result ended on a refusal, walked back from that result.
    /// Only the last thing the agent said counts: an earlier refusal was recovered from. `line` is
    /// a closure so that only that one row is ever parsed.
    public static func endedTurn(
        walkingBack rows: some Sequence<(kind: MessageKind, line: () -> JSONValue?)>
    ) -> Bool {
        for row in rows {
            switch row.kind {
            case .user, .result: return false
            case .assistantText: return row.line()?["error"]?.stringValue == errorToken
            default: continue
            }
        }
        return false
    }

    public var lead: String {
        switch self {
        case .signedOut:
            "Claude Code could not sign in to this chat's account, so nothing can run until you sign "
                + "in again. Nothing is lost: once you have, send your message again."
        case .environmentCredential(let variable):
            "Claude Code was refused with the credential in \(variable), which is set in the environment "
                + "Bloom runs in and is used instead of any login. Correct or remove it, restart Bloom, "
                + "then send your message again."
        }
    }
}
