import Foundation

/// What Bloom knows about every login a chat could continue on: the CLI's own, and each profile
/// in Settings > Agents that answered its last usage ask.
public struct AccountReadings: Sendable, Hashable {
    /// The CLI's own login, the one a chat bound to `system` runs under.
    public var system: [AgentQuota]
    /// Whether that login answered at all. A login with no plan and no window is signed out.
    public var isSystemSignedIn: Bool
    /// Only the profiles that answered: `ProfileUsage` drops a signed out home.
    public var profiles: [ProfileUsage]

    public init(system: [AgentQuota], isSystemSignedIn: Bool, profiles: [ProfileUsage]) {
        self.system = system
        self.isSystemSignedIn = isSystemSignedIn
        self.profiles = profiles
    }

    /// `systemAccount` is the CLI's last answer, nil before the first one. A signed out CLI still
    /// answers, with no plan and no window, so an answer alone proves nothing: the same rule as
    /// `AgentQuotaSources.report(profiles:)`. `system` comes from the store and keeps its rows
    /// until they reset, so only windows as recent as that answer count.
    public init(system: [AgentQuota], systemAccount: AgentAccount?, profiles: [ProfileUsage]) {
        let isSignedIn = if let systemAccount {
            systemAccount.plan != nil || system.contains {
                $0.observedAt.timeIntervalSince(systemAccount.observedAt) > -Self.storedDateTolerance
            }
        } else {
            !system.isEmpty
        }
        self.init(system: system, isSystemSignedIn: isSignedIn, profiles: profiles)
    }

    /// A date read back from the store can differ from the one written by a rounding error.
    private static let storedDateTolerance: TimeInterval = 1
}

/// An account a chat can move to, with the windows that decided it.
public struct AccountSwitchCandidate: Sendable, Hashable, Identifiable {
    /// Nil for the CLI's own login.
    public var profile: AgentAccountProfile?
    /// The windows that would stop the next turn, for the figures beside the name.
    public var windows: [AgentQuota]

    public var id: String { profile?.id.rawValue ?? "system" }
    public var name: String { profile?.name ?? "Default account" }

    /// The fullest of those windows. Unreported counts as empty: Claude Code only states
    /// `utilization` once a warning threshold is passed.
    public var mostUsed: Double { windows.map { $0.fraction ?? 0 }.max() ?? 0 }

    /// Signed in, but one of those windows is spent too: shown so the menu does not read as if no
    /// other account existed, and not offered.
    public var isSpent: Bool { windows.contains { QuotaSeverity.of($0.fraction) == .spent } }

    /// "azur: 5 hours 12%, Week 40%", shortest window first, unreported windows left out.
    public var summary: String {
        let figures = windows
            .sorted { ($0.window.duration ?? .infinity) < ($1.window.duration ?? .infinity) }
            .compactMap { quota in
                quota.fraction.map { "\(quota.window.label) \(Int(($0 * 100).rounded()))%" }
            }
        let described = figures.isEmpty ? name : "\(name): \(figures.joined(separator: ", "))"
        return isSpent ? "\(described) (no room left)" : described
    }

    public init(profile: AgentAccountProfile?, windows: [AgentQuota]) {
        self.profile = profile
        self.windows = windows
    }
}

/// Which accounts a chat stopped by its allowance can carry on with.
///
/// Claude Code only: its thread is a file under the account's config directory that can be copied
/// to another one (see `ClaudeThreadCopy`). Codex keeps its threads behind its app server.
public enum AccountSwitch {
    /// Said before the switch, because the provider's prompt cache belongs to the account.
    public static let cacheNote = "Bloom copies the chat and its file history to the selected account. "
        + "The first message uses more of its allowance because Claude reads the whole chat again."

    /// What the menu says above the accounts: the cache note, and the backgrounded commands the
    /// switch stops, since they are in the old process's group and cannot follow the chat.
    public static func note(stoppingCommands count: Int) -> String {
        guard count > 0 else { return cacheNote }
        return "Continuing stops \(Counted.of(count, "background command")) still running in this chat. "
            + cacheNote
    }

    public static func isSupported(_ kind: AgentKind) -> Bool { kind == .claudeCode }

    /// Every signed in account other than `current`: those whose blocking windows have room first,
    /// emptiest first, then the spent ones (`isSpent`). `hitWindow` is the window the failed turn
    /// named (`LimitHit.window`), which may be a model scoped week that only applies to some chats.
    public static func candidates(
        leaving current: QuotaOwner,
        kind: AgentKind,
        readings: AccountReadings,
        hitWindow: String? = nil,
        at now: Date = Date()
    ) -> [AccountSwitchCandidate] {
        guard isSupported(kind) else { return [] }
        var accounts: [AccountSwitchCandidate] = []
        if current != .system, readings.isSystemSignedIn {
            accounts.append(AccountSwitchCandidate(profile: nil, windows: readings.system))
        }
        for usage in readings.profiles where usage.profile.kind == kind && current != .profile(usage.id) {
            accounts.append(AccountSwitchCandidate(profile: usage.profile, windows: usage.quotas))
        }
        let rule = BlockingWindows(kind: kind, hitWindow: hitWindow, now: now)
        return accounts
            .map { account in
                var trimmed = account
                trimmed.windows = rule.filter(account.windows)
                return trimmed
            }
            .enumerated()
            .sorted { ($0.element.isSpent ? 1 : 0, $0.element.mostUsed, $0.offset)
                < ($1.element.isSpent ? 1 : 0, $1.element.mostUsed, $1.offset) }
            .map(\.element)
    }

    /// The windows that stop every turn on the account (`five_hour`, `seven_day`), plus the one
    /// the failed turn hit. A spent `seven_day_opus` does not stop a Sonnet chat, so other
    /// qualified weeks do not exclude an account.
    private struct BlockingWindows {
        let kind: AgentKind
        let hitWindow: String?
        let now: Date

        func filter(_ quotas: [AgentQuota]) -> [AgentQuota] {
            quotas.filter { quota in
                guard quota.provider == kind, !quota.window.isCreditBalance,
                      !quota.hasExpired(at: now) else { return false }
                let appliesToEveryModel = QuotaWindow.words(after: 2, of: quota.window.key).isEmpty
                return appliesToEveryModel || quota.window.key == hitWindow
            }
        }
    }
}
