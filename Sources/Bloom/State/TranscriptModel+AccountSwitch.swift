import Foundation
import BloomCore

/// Carrying a chat stopped by its allowance on to another login that has room. The CLI thread is
/// copied to that login's home, the chat is bound to it, and the turn is picked up with
/// `LimitResume.prompt`. The decisions are `AccountSwitch` and `ClaudeThreadCopy`, in the core.
extension TranscriptModel {
    /// Whether there is another login to offer at all. Read into the footer's content key, so a
    /// menu that appears with the first profile reading after launch re-measures the row.
    var hasAccountsToOffer: Bool {
        AccountSwitch.isSupported(session.agentKind)
            && app.profileUsage.contains { $0.profile.kind == session.agentKind }
    }

    /// Whether the turn closing this chat can move to another login.
    func offersAccountSwitch(after result: AgentResult) -> Bool {
        hasAccountsToOffer && workspace != nil && !usesInteractiveTerminal && LimitResume.isLimitHit(result)
    }

    /// Nil while the chat's own login is still being read.
    func accountSwitchCandidates(hitWindow: String?) -> [AccountSwitchCandidate]? {
        guard let quotaOwner else { return nil }
        return AccountSwitch.candidates(
            leaving: quotaOwner, kind: session.agentKind,
            readings: app.accountReadings(for: session.agentKind), hitWindow: hitWindow
        )
    }

    /// Fresh figures for the menu: the chat's login, then every account's usage.
    func prepareAccountSwitch() async {
        _ = await resolvedQuotaOwner()
        await app.refreshQuotas(after: QuotaPollSchedule.onDemandFloor)
    }

    func switchAccount(to candidate: AccountSwitchCandidate) async {
        guard await moveThread(to: candidate) else {
            // Whatever was sent meanwhile was held for the switch.
            await drain()
            return
        }
        await submit(LimitResume.prompt)
    }

    /// The backgrounded commands the switch stops along with the old process.
    var commandsStoppedByAccountSwitch: Int { subagents.runningCommands.count }

    /// A backgrounded command does not count: it is stopped with the old process.
    private var isIdleForAccountSwitch: Bool {
        !isRunning && !isAwaitingPermission && sending == nil && pendingDeliveries.isEmpty
            && !subagents.isWorking
    }

    private func moveThread(to candidate: AccountSwitchCandidate) async -> Bool {
        guard let store = app.store, let threadID = session.agentSessionID, quotaOwner != nil,
              !isSwitchingAccount else { return false }
        guard isIdleForAccountSwitch else {
            refuseSwitch(to: candidate, because: "The chat is still busy. Try again once it has stopped.")
            return false
        }
        isSwitchingAccount = true
        defer { isSwitchingAccount = false }
        // Paused rather than called off, so a failed switch leaves the chat waiting as it was.
        let paused = limitResumeWatch.watching
        limitResumeWatch.cancel()
        // The old process must be gone before the copy, or it could write to the old thread after.
        guard await releaseProviderStoppingCommands() else {
            refuseSwitch(to: candidate, because: "The agent is still working.", resuming: paused)
            return false
        }
        do {
            try await copyThread(threadID, to: candidate.profile, in: store)
            try await store.bindAccount(candidate.profile?.id, to: session)
        } catch {
            refuseSwitch(to: candidate, because: error.readableMessage, resuming: paused)
            return false
        }
        moveQuotaOwner(to: candidate.profile)
        await callOffLimitResume()
        return true
    }

    /// From the login the chat is bound to, as the store says, into `profile`'s home.
    private func copyThread(_ threadID: String, to profile: AgentAccountProfile?, in store: Store) async throws {
        let environment = Shell.environment()
        let current = try await store.accountForPreview(session: session)
        let source = ClaudeThreadCopy.home(accountHome: current.map(store.agentAccountHome), environment: environment)
        let target = ClaudeThreadCopy.home(accountHome: profile.map(store.agentAccountHome), environment: environment)
        let outcome = try await Task.detached(priority: .userInitiated) {
            try ClaudeThreadCopy.copy(sessionID: threadID, from: source, to: target)
        }.value
        if case .copiedKeepingBackup(let backup) = outcome {
            Log.accounts.notice("kept the account's own copy of the thread at \(backup, privacy: .public)")
        }
    }

    private func refuseSwitch(
        to candidate: AccountSwitchCandidate, because reason: String, resuming paused: LimitResume? = nil
    ) {
        if let paused { continueAfterLimitResets(hitAt: paused.hitAt, notBefore: paused.notBefore) }
        app.alert = BloomAlert(title: "Could not continue on \(candidate.name)", message: reason)
    }
}
