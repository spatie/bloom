import Foundation
import BloomCore

/// Signing a chat's own account in again, from under the turn that failed because it was signed
/// out. The chat stays bound to the account it first ran on, so that is the one the sheet is for,
/// whatever the project's default has become since. See `AuthenticationRefusal`.
///
/// Nothing restarts the agent afterwards, because a running `claude` reads the new login on its next
/// turn. Measured on 17 December 2026: a process refused at 05:50 answered at 06:15, after a login
/// in between, still reporting 2.1.333 although 2.1.351 had been installed at 05:56.
extension TranscriptModel {
    var authenticationRefusal: AuthenticationRefusal {
        .of(owner: quotaOwner, environment: Shell.environment())
    }

    func requestSignIn() async {
        guard let store = app.store else { return }
        let kind = session.agentKind
        do {
            let profile = try await store.accountForPreview(session: session)
            let overrides = await AgentCatalog.executablePathOverrides(in: store)
            signInRequest = AgentSignInSheet.Request(
                kind: kind,
                executable: AgentCatalog.executable(for: kind, override: overrides[kind]),
                isSwitchingAccount: false,
                profile: profile,
                accountHome: profile.map(store.agentAccountHome)
            )
        } catch {
            app.alert = BloomAlert(title: "Could not open the sign-in", message: error.readableMessage)
        }
    }
}
