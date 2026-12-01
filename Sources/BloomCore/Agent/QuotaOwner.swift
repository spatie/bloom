import Foundation

/// Which login an allowance report describes: the system's own CLI home, or one of the extra
/// accounts configured in Settings.
///
/// **A turn's `rate_limit_event` used to be written to the system account whatever login ran the
/// turn.** Two Team logins measured on 1 December 2026 had five hour windows resetting at 23:00
/// and 23:10. Every turn on the second one landed on the first one's row, `QuotaMerge` read ten
/// minutes of difference as a window that had turned over and dropped the percentage, and the
/// system card said "No data" until the next poll put it back, a turn later to be blanked again.
/// Above the warning threshold it was worse: the card showed the other account's figure.
///
/// So a report is routed by the chat that heard it, and anything that waits on an allowance reads
/// the windows of the login it is waiting on.
public enum QuotaOwner: Sendable, Hashable {
    case system
    case profile(AgentAccountProfileID)

    /// `nil` is what `Store.accountForLaunch` answers for a chat bound to the system login.
    public init(_ profile: AgentAccountProfile?) {
        self = profile.map { .profile($0.id) } ?? .system
    }

    /// The windows this login's card shows. A profile nobody has polled yet has none, which a
    /// waiting resume reads as "keep checking" rather than as an allowance that is back.
    public func quotas(system: [AgentQuota], profiles: [ProfileUsage]) -> [AgentQuota] {
        switch self {
        case .system: return system
        case .profile(let id): return profiles.first { $0.id == id }?.quotas ?? []
        }
    }
}

extension ProfileUsage {
    /// `readings` with a turn's report folded into the one profile it came from, by the same rule
    /// as the system account's (see `QuotaMerge`).
    ///
    /// A profile that is not in `readings` is left out rather than added: the list follows the
    /// order chosen in Settings and carries the plan, and both arrive with the next poll.
    public static func recording(
        _ reported: [AgentQuota],
        for id: AgentAccountProfileID,
        in readings: [ProfileUsage]
    ) -> [ProfileUsage] {
        guard !reported.isEmpty else { return readings }
        return readings.map { reading in
            guard reading.id == id else { return reading }
            var updated = reading
            updated.quotas = QuotaMerge.merged(reading.quotas, with: reported)
            return updated
        }
    }

    /// A finished profile poll, applied over what is held now, in the order of `profiles`.
    ///
    /// The poll started from a copy taken before it went out. A turn's report recorded meanwhile
    /// would be overwritten, and a failed ask hands back that older copy, so a "spent" heard
    /// during the ask vanished and a waiting resume could not see it. Folding the poll over the
    /// current windows keeps whichever reading is newer, by `QuotaMerge`'s rule.
    public static func applying(
        _ readings: [ProfileUsage],
        to profiles: [AgentAccountProfile],
        over current: [ProfileUsage]
    ) -> [ProfileUsage] {
        let polled = Dictionary(readings.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let held = Dictionary(current.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        return profiles.compactMap { profile in
            guard var reading = polled[profile.id] else { return nil }
            reading.profile = profile
            reading.quotas = QuotaMerge.merged(held[profile.id]?.quotas ?? [], with: reading.quotas)
            return reading
        }
    }
}
