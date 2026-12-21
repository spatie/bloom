import Foundation
import BloomCore

/// Carrying a chat stopped by its allowance on to another login that has room. The CLI thread is
/// copied to that login's home, the chat is bound to it, and the turn is picked up with
/// `LimitResume.prompt`. The decisions are `AccountSwitch` and `ClaudeThreadCopy`, in the core.
extension TranscriptModel {
    /// Whether the turn closing this chat can move to another login.
    func offersAccountSwitch(after result: AgentResult) -> Bool {
        hasAccountsToOffer && workspace != nil && offersLimitResume(after: result)
    }

    func switchAccount(to candidate: AccountSwitchCandidate) async {
        guard await moveThread(to: candidate) else {
            // Whatever was sent meanwhile was held for the switch.
            await drain()
            return
        }
        // Anything said meanwhile replaces the continuation, as it does in `submit`.
        guard pendingDeliveries.isEmpty else {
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
        guard let store = accountSwitchStore, let threadID = session.agentSessionID,
              !isSwitchingAccount else { return false }
        guard isIdleForAccountSwitch else {
            refuseSwitch(to: candidate, because: "The chat is still busy, or a message is still waiting to be sent.")
            return false
        }
        isSwitchingAccount = true
        defer { isSwitchingAccount = false }
        let homes: ThreadHomes
        do {
            homes = try await threadHomes(to: candidate.profile, in: store)
            // Before the old process and its background commands are stopped, so that a thread
            // the other login holds another version of refuses the switch with nothing lost.
            try await Task.detached(priority: .userInitiated) {
                try ClaudeThreadCopy.check(sessionID: threadID, from: homes.source, to: homes.target)
            }.value
        } catch {
            refuseSwitch(to: candidate, because: error.readableMessage)
            return false
        }
        // Paused rather than called off, so a failed switch leaves the chat waiting as it was.
        let paused = limitResumeWatch.watching
        limitResumeWatch.cancel()
        // The old process must be gone before the copy, or it could write to the old thread after.
        guard await releaseProviderStoppingCommands() else {
            refuseSwitch(to: candidate, because: "The agent has not stopped yet. Try again in a moment.", resuming: paused)
            return false
        }
        do {
            let changes = try await Task.detached(priority: .userInitiated) {
                try ClaudeThreadCopy.copy(sessionID: threadID, from: homes.source, to: homes.target)
            }.value
            do {
                try await store.bindAccount(candidate.profile?.id, to: session)
            } catch {
                // The chat stays on its old login, so the other one gets back the home it had.
                await undo(changes)
                throw error
            }
        } catch {
            refuseSwitch(to: candidate, because: error.readableMessage, resuming: paused)
            return false
        }
        moveQuotaOwner(to: candidate.profile)
        await callOffLimitResume()
        return true
    }

    private struct ThreadHomes: Sendable {
        let source: String
        let target: String
    }

    /// From the login the chat is bound to, as the store says, into `profile`'s home.
    private func threadHomes(to profile: AgentAccountProfile?, in store: Store) async throws -> ThreadHomes {
        let environment = Shell.environment()
        let current = try await store.accountForPreview(session: session)
        return ThreadHomes(
            source: ClaudeThreadCopy.home(accountHome: current.map(store.agentAccountHome), environment: environment),
            target: ClaudeThreadCopy.home(accountHome: profile.map(store.agentAccountHome), environment: environment)
        )
    }

    private func undo(_ changes: ClaudeThreadCopy.Changes) async {
        do {
            try await Task.detached(priority: .userInitiated) { try changes.undo() }.value
        } catch {
            Log.accounts.error("could not take the copied thread back out: \(error.readableMessage, privacy: .public)")
        }
    }

    private func refuseSwitch(
        to candidate: AccountSwitchCandidate, because reason: String, resuming paused: LimitResume? = nil
    ) {
        // A message sent meanwhile is delivered once the switch lets go, and it replaces the
        // continuation as it does in `submit`.
        if let paused, pendingDeliveries.isEmpty {
            continueAfterLimitResets(hitAt: paused.hitAt, notBefore: paused.notBefore)
        }
        showAccountSwitchAlert(reason, account: candidate.name)
    }
}
