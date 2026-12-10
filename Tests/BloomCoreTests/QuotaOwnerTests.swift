import Foundation
import Testing
@testable import BloomCore

private let ownerNow = Date(timeIntervalSince1970: 1_796_166_000)
private let systemReset = ownerNow + 3_600
/// Ten minutes after the system login's reset, as measured on two Team logins.
private let profileReset = systemReset + 600

private func session(_ measure: QuotaMeasure, resetsAt: Date, observedAt: Date) -> AgentQuota {
    AgentQuota(
        provider: .claudeCode, window: .named("five_hour"), measure: measure,
        resetsAt: resetsAt, observedAt: observedAt
    )
}

private final class AnswerClock: @unchecked Sendable {
    private let lock = NSLock()
    private var stamp: Date?
    var lastRead: Date? { lock.withLock { stamp } }
    func mark() { lock.withLock { stamp = Date() } }
}

private struct ClockedSource: AgentQuotaSource {
    static let provider = AgentKind.claudeCode
    let clock: AnswerClock
    func read() async -> Data? {
        clock.mark()
        return Data("""
        {"rate_limits_available":true,"subscription_type":"team",
         "rate_limits":{"five_hour":{"utilization":31,"resets_at":"2026-12-01T23:00:00Z"}}}
        """.utf8)
    }
}

@Suite("Allowance reports routed to the login that ran the turn")
struct QuotaOwnerTests {
    private let team = AgentAccountProfile(kind: .claudeCode, name: "Team")

    @Test func aChatBoundToNoProfileReportsToTheSystemLogin() {
        #expect(QuotaOwner(nil) == .system)
        #expect(QuotaOwner(team) == .profile(team.id))
    }

    /// The bug, written down: the same report on the system row blanks it, on its own row it
    /// keeps the figure the poll measured.
    @Test func aProfileTurnKeepsItsOwnFigureAndLeavesTheSystemRowAlone() throws {
        let systemRow = session(.fraction(0.31), resetsAt: systemReset, observedAt: ownerNow)
        let profileRow = session(.fraction(0.26), resetsAt: profileReset, observedAt: ownerNow)
        let belowThreshold = session(.unknown, resetsAt: profileReset, observedAt: ownerNow + 30)

        #expect(QuotaMerge.resolve(belowThreshold, against: systemRow).measure == .unknown)

        let readings = [ProfileUsage(profile: team, quotas: [profileRow])]
        let recorded = ProfileUsage.recording([belowThreshold], for: team.id, in: readings)
        let row = try #require(recorded.first?.quotas.first)
        #expect(row.measure == .fraction(0.26))
        #expect(row.observedAt == ownerNow + 30)
        #expect(QuotaOwner.profile(team.id).quotas(system: [systemRow], profiles: recorded) == [row])
        #expect(QuotaOwner.system.quotas(system: [systemRow], profiles: recorded) == [systemRow])
    }

    @Test func aReportForAProfileNotYetPolledAddsNothing() {
        let other = ProfileUsage(profile: AgentAccountProfile(kind: .claudeCode, name: "Other"), quotas: [])
        let report = session(.fraction(0.5), resetsAt: profileReset, observedAt: ownerNow)
        #expect(ProfileUsage.recording([report], for: team.id, in: [other]) == [other])
        #expect(ProfileUsage.recording([], for: other.id, in: [other]) == [other])
    }

    /// A failed ask hands back the copy taken before the poll went out. A "spent" heard from a
    /// turn meanwhile must survive it, or a waiting resume never sees the wall.
    @Test func aPollAppliedLaterKeepsAReportHeardWhileItWasOut() throws {
        let before = session(.fraction(0.26), resetsAt: profileReset, observedAt: ownerNow)
        let spent = session(.fraction(1), resetsAt: profileReset, observedAt: ownerNow + 30)
        let staleCopy = [ProfileUsage(profile: team, quotas: [before])]
        let held = ProfileUsage.recording([spent], for: team.id, in: staleCopy)
        let renamed = AgentAccountProfile(id: team.id, kind: .claudeCode, name: "Team (renamed)")

        let applied = ProfileUsage.applying(staleCopy, to: [renamed], over: held)
        let reading = try #require(applied.first)
        #expect(reading.profile.name == "Team (renamed)")
        #expect(reading.quotas.first?.measure == .fraction(1))

        // A later poll that has seen the window turn over wins over the wall heard before it.
        let fresher = [ProfileUsage(profile: team, quotas: [
            session(.fraction(0.4), resetsAt: profileReset + 18_000, observedAt: ownerNow + 60),
        ])]
        #expect(ProfileUsage.applying(fresher, to: [team], over: held).first?.quotas.first?.measure == .fraction(0.4))
        #expect(ProfileUsage.applying(fresher, to: [], over: held).isEmpty)

        // Settings order wins, and a profile the poll did not answer for is signed out.
        let personal = AgentAccountProfile(kind: .claudeCode, name: "Personal")
        let silent = AgentAccountProfile(kind: .claudeCode, name: "Silent")
        let both = fresher + [ProfileUsage(profile: personal, quotas: [])]
        let ordered = ProfileUsage.applying(both, to: [personal, silent, team], over: held)
        #expect(ordered.map(\.profile.name) == ["Personal", "Team"])
    }

    /// A resume waiting on a login nobody has polled must keep checking, never see an allowance.
    @Test func anUnpolledProfileHasNoWindows() {
        let systemRow = session(.fraction(0.1), resetsAt: systemReset, observedAt: ownerNow)
        #expect(QuotaOwner.profile(team.id).quotas(system: [systemRow], profiles: []).isEmpty)
    }

    /// An event that lands while the ask is out must not make the answer look older than it is.
    @Test func aPollIsStampedWhenItsAnswerArrives() async throws {
        let clock = AnswerClock()
        let report = await AgentQuotaSources.report([ClockedSource(clock: clock)])
        let readAt = try #require(clock.lastRead)
        let row = try #require(report.quotas.first)
        #expect(row.observedAt >= readAt)

        let profiles = await AgentQuotaSources.report(
            profiles: [team], home: { _ in "/profiles/team" },
            makeSource: { _, _ in ClockedSource(clock: clock) }
        )
        let profileReadAt = try #require(clock.lastRead)
        let profileRow = try #require(profiles.first?.quotas.first)
        #expect(profileRow.observedAt >= profileReadAt)
    }
}
