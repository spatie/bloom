import Foundation

/// Allowances for one configured CLI home. These never enter the default account's quota store,
/// severity or notices. A chat on this login reports into them and waits out its own limit on
/// them (see `QuotaOwner`).
public struct ProfileUsage: Sendable, Hashable, Identifiable {
    public var profile: AgentAccountProfile
    public var quotas: [AgentQuota]
    public var account: AgentAccount?
    public var id: AgentAccountProfileID { profile.id }

    public init(profile: AgentAccountProfile, quotas: [AgentQuota], account: AgentAccount? = nil) {
        self.profile = profile
        self.quotas = quotas
        self.account = account
    }
}

extension ProfileUsage {
    /// Readings carried over to the profiles as Settings now holds them: in their order, under
    /// their current name, without the removed ones. A profile with no reading yet waits for the
    /// next poll rather than appearing empty.
    public static func relabelled(
        _ readings: [ProfileUsage], to profiles: [AgentAccountProfile]
    ) -> [ProfileUsage] {
        let byID = Dictionary(readings.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        return profiles.compactMap { profile in
            guard var reading = byID[profile.id] else { return nil }
            reading.profile = profile
            return reading
        }
    }
}

extension AgentQuotaSources {
    /// Each home is asked concurrently, but results retain the order chosen in Settings. A failed
    /// ask keeps the previous reading; an answer with no windows or plan means signed out.
    /// Leaving `now` out stamps each answer when it arrives, as the system account's ask does.
    public static func report(
        profiles: [AgentAccountProfile],
        known: [ProfileUsage] = [],
        home: @Sendable (AgentAccountProfile) -> String,
        environment: [String: String] = Shell.environment(),
        at now: Date? = nil,
        makeSource: @Sendable (AgentKind, [String: String]) -> (any AgentQuotaSource)? = accountSource
    ) async -> [ProfileUsage] {
        let previous = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        return await withTaskGroup(of: ProfileUsage?.self) { group in
            for profile in profiles {
                let environment = AgentAccountEnvironment.applying(
                    kind: profile.kind, home: home(profile), to: environment
                )
                guard let source = makeSource(profile.kind, environment) else { continue }
                let old = previous[profile.id]
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    guard let payload = await source.read() else {
                        return old.map { ProfileUsage(profile: profile, quotas: $0.quotas, account: $0.account) }
                    }
                    let answeredAt = now ?? Date()
                    let quotas = AgentQuotaAdapters.quotas(fromRateLimitEvent: payload, at: answeredAt)
                    var account = AgentAccountReader.account(from: payload, at: answeredAt)
                    guard !quotas.isEmpty || account?.plan != nil else { return nil }
                    if var current = account, let prior = old?.account {
                        current.plan = current.plan ?? prior.plan
                        current.credits = current.credits ?? prior.credits
                        current.resetCredits = current.resetCredits ?? prior.resetCredits
                        account = current
                    } else if account == nil {
                        account = old?.account
                    }
                    return ProfileUsage(
                        profile: profile,
                        quotas: QuotaMerge.merged(old?.quotas ?? [], with: quotas),
                        account: account
                    )
                }
            }
            var readings: [AgentAccountProfileID: ProfileUsage] = [:]
            for await reading in group {
                if let reading { readings[reading.id] = reading }
            }
            return profiles.compactMap { readings[$0.id] }
        }
    }

    public static func accountSource(
        for kind: AgentKind, environment: [String: String]
    ) -> (any AgentQuotaSource)? {
        switch kind {
        case .claudeCode: return ClaudeCodeQuotaSource(environment: environment)
        case .codex: return CodexQuotaSource(environment: environment)
        case .mistral: return MistralQuotaSource(environment: environment)
        case .grok, .cursor, .openCode: return nil
        }
    }
}
