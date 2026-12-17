import Testing
import Foundation
@testable import BloomCore

/// What Claude Code 2.1.333 wrote on 17 December 2026 for a turn on an account whose login had
/// expired, cut down to the fields that matter. The result says nothing about the login.
private let refusedReply = #"""
{"type":"assistant","message":{"model":"<synthetic>","role":"assistant","content":[{"type":"text","text":"Failed to authenticate: OAuth session expired and could not be refreshed"}]},"error":"authentication_failed","session_id":"s"}
"""#
private let refusedResult = #"""
{"type":"result","subtype":"success","is_error":true,"terminal_reason":"api_error","api_error_status":null,"stop_reason":"stop_sequence","result":"Failed to authenticate: OAuth session expired and could not be refreshed","session_id":"s"}
"""#

@Suite("A turn that could not authenticate")
struct AuthenticationRefusalTests {
    private typealias Row = (kind: MessageKind, line: () -> JSONValue?)

    private static func row(_ kind: MessageKind, _ json: String = "{}") -> Row {
        (kind: kind, line: { JSONValue.parse(Data(json.utf8)) })
    }

    @Test func readsTheTokenOffTheLastReply() {
        let turn = [Self.row(.system), Self.row(.assistantText, refusedReply), Self.row(.user)]
        #expect(AuthenticationRefusal.endedTurn(walkingBack: turn))
    }

    @Test func leavesOtherFailuresAlone() {
        let dropped = [Self.row(.assistantText, #"{"type":"assistant","error":"server_error"}"#)]
        #expect(!AuthenticationRefusal.endedTurn(walkingBack: dropped))
        #expect(!AuthenticationRefusal.endedTurn(walkingBack: [Row]()))
    }

    @Test func ignoresARefusalTheTurnRecoveredFrom() {
        let recovered = [Self.row(.assistantText), Self.row(.assistantText, refusedReply)]
        #expect(!AuthenticationRefusal.endedTurn(walkingBack: recovered))
    }

    /// A turn another agent opened has no user row, so the older turn's result is the boundary.
    @Test(arguments: [MessageKind.user, .result])
    func neverBorrowsAnOlderTurnsRefusal(boundary: MessageKind) {
        let older = [Self.row(.system), Self.row(boundary), Self.row(.assistantText, refusedReply)]
        #expect(!AuthenticationRefusal.endedTurn(walkingBack: older))
    }

    @Test func anEnvironmentCredentialIsNotASignedOutAccount() {
        let key = ["ANTHROPIC_API_KEY": "bad"]
        #expect(AuthenticationRefusal.of(owner: .system, environment: key)
            == .environmentCredential(variable: "ANTHROPIC_API_KEY"))
        #expect(AuthenticationRefusal.of(owner: .system, environment: [:]) == .signedOut)
        #expect(AuthenticationRefusal.of(owner: .system, environment: ["ANTHROPIC_API_KEY": ""]) == .signedOut)
    }

    /// An additional account is launched without the key and the OAuth token, and with the rest.
    @Test func anAdditionalAccountIsOnlyRefusedOnWhatItInherits() {
        let owner = QuotaOwner.profile(AgentAccountProfileID("work"))
        let dropped = ["ANTHROPIC_API_KEY": "bad", "CLAUDE_CODE_OAUTH_TOKEN": "bad"]
        #expect(AuthenticationRefusal.of(owner: owner, environment: dropped) == .signedOut)
        #expect(AuthenticationRefusal.of(owner: owner, environment: ["ANTHROPIC_AUTH_TOKEN": "bad"])
            == .environmentCredential(variable: "ANTHROPIC_AUTH_TOKEN"))
    }

    @Test func leadsTheFailureWithTheRefusal() throws {
        guard case .result(let result)? = AgentEvent.decode(line: refusedResult) else {
            Issue.record("not a result")
            return
        }
        let failure = try #require(TurnFailure.of(result, refusal: .signedOut))
        #expect(failure.lead == AuthenticationRefusal.signedOut.lead)
        #expect(failure.clisOwnWords == "Failed to authenticate: OAuth session expired and could not be refreshed")

        let credential = TurnFailure.of(result, refusal: .environmentCredential(variable: "ANTHROPIC_API_KEY"))
        #expect(credential?.lead?.contains("ANTHROPIC_API_KEY") == true)
    }
}
