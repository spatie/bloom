import Testing
import Foundation
@testable import BloomCore

private let now = Date(timeIntervalSince1970: 1_789_760_000)
private let later = now.addingTimeInterval(3 * 3600)

private func window(_ key: String, _ fraction: Double?, resetsAt: Date? = later) -> AgentQuota {
    AgentQuota(
        provider: .claudeCode, window: .named(key), measure: fraction.map { .fraction($0) } ?? .unknown,
        resetsAt: resetsAt, observedAt: now
    )
}

private func usage(_ name: String, _ quotas: [AgentQuota], kind: AgentKind = .claudeCode) -> ProfileUsage {
    ProfileUsage(profile: AgentAccountProfile(kind: kind, name: name), quotas: quotas)
}

@Suite("Choosing an account to continue a chat on")
struct AccountSwitchTests {
    @Test func offersSignedInAccountsWithRoomEmptiestFirst() {
        let busy = usage("busy", [window("five_hour", 0.8), window("seven_day", 0.4)])
        let quiet = usage("quiet", [window("five_hour", 0.1), window("seven_day", 0.3)])
        let readings = AccountReadings(system: [], isSystemSignedIn: false, profiles: [busy, quiet])

        let candidates = AccountSwitch.candidates(leaving: .system, kind: .claudeCode, readings: readings, at: now)

        #expect(candidates.map(\.name) == ["quiet", "busy"])
    }

    /// A spent account is still listed, so the menu never reads as if no other login existed.
    @Test func listsSpentAccountsLastAndLeavesOutTheCurrentOne() {
        let current = usage("current", [window("five_hour", 0.2)])
        let spent = usage("spent", [window("five_hour", 1)])
        let free = usage("free", [window("five_hour", 0.5)])
        let readings = AccountReadings(
            system: [window("seven_day", 1)], isSystemSignedIn: true, profiles: [current, spent, free]
        )

        let candidates = AccountSwitch.candidates(
            leaving: .profile(current.id), kind: .claudeCode, readings: readings, at: now
        )

        #expect(candidates.map(\.name) == ["free", "Default account", "spent"])
        #expect(candidates.map(\.isSpent) == [false, true, true])
    }

    @Test func offersTheDefaultLoginOnlyToAChatOnAProfile() {
        let profile = usage("azur", [window("five_hour", 1)])
        let readings = AccountReadings(system: [window("five_hour", 0.2)], isSystemSignedIn: true, profiles: [profile])

        let fromProfile = AccountSwitch.candidates(leaving: .profile(profile.id), kind: .claudeCode, readings: readings, at: now)
        let fromDefault = AccountSwitch.candidates(leaving: .system, kind: .claudeCode, readings: readings, at: now)

        #expect(fromProfile.map(\.profile) == [nil])
        // Listed so the menu is not empty, but spent, so not offered.
        #expect(fromDefault.map(\.profile?.name) == ["azur"])
        #expect(fromDefault.map(\.isSpent) == [true])
    }

    /// What claude 2.1.351 answers under an empty config directory.
    @Test func aSignedOutDefaultLoginIsNotOffered() throws {
        let answer = Data(#"{"session":{"total_cost_usd":0},"subscription_type":null,"rate_limits":null}"#.utf8)
        let signedOut = try #require(AgentAccountReader.account(from: answer, at: now))
        let staleWindow = AgentQuota(
            provider: .claudeCode, window: .named("seven_day"), measure: .fraction(0.2),
            resetsAt: later, observedAt: now.addingTimeInterval(-600)
        )

        let neverSignedIn = AccountReadings(system: [], systemAccount: signedOut, profiles: [])
        let signedOutSince = AccountReadings(system: [staleWindow], systemAccount: signedOut, profiles: [])

        #expect(!neverSignedIn.isSystemSignedIn)
        #expect(!signedOutSince.isSystemSignedIn)
    }

    @Test func aDefaultLoginWithAPlanOrAFreshWindowIsSignedIn() {
        let withPlan = AgentAccount(provider: .claudeCode, plan: "Max", observedAt: now)
        let withoutPlan = AgentAccount(provider: .claudeCode, observedAt: now)
        let reported = [window("five_hour", 0.2)]

        #expect(AccountReadings(system: [], systemAccount: withPlan, profiles: []).isSystemSignedIn)
        #expect(AccountReadings(system: reported, systemAccount: withoutPlan, profiles: []).isSystemSignedIn)
        #expect(AccountReadings(system: reported, systemAccount: nil, profiles: []).isSystemSignedIn)
        #expect(!AccountReadings(system: [], systemAccount: nil, profiles: []).isSystemSignedIn)
    }

    @Test func aSpentModelWeekOnlyCountsWhenItIsTheOneHit() {
        let opusSpent = usage("opus spent", [window("five_hour", 0.1), window("seven_day_opus", 1)])
        let readings = AccountReadings(system: [], isSystemSignedIn: false, profiles: [opusSpent])

        let afterSessionLimit = AccountSwitch.candidates(
            leaving: .system, kind: .claudeCode, readings: readings, hitWindow: "five_hour", at: now
        )
        let afterOpusWeek = AccountSwitch.candidates(
            leaving: .system, kind: .claudeCode, readings: readings, hitWindow: "seven_day_opus", at: now
        )

        #expect(afterSessionLimit.map(\.isSpent) == [false])
        #expect(afterOpusWeek.map(\.isSpent) == [true])
    }

    @Test func aWindowThatHasResetNoLongerBlocks() {
        let reset = usage("reset", [window("five_hour", 1, resetsAt: now.addingTimeInterval(-60))])
        let readings = AccountReadings(system: [], isSystemSignedIn: false, profiles: [reset])

        let candidates = AccountSwitch.candidates(leaving: .system, kind: .claudeCode, readings: readings, at: now)

        #expect(candidates.map(\.name) == ["reset"])
        #expect(candidates.first?.windows.isEmpty == true)
    }

    @Test func onlyClaudeCodeCanSwitch() {
        let codex = usage("codex", [], kind: .codex)
        let readings = AccountReadings(system: [], isSystemSignedIn: true, profiles: [codex])

        #expect(AccountSwitch.candidates(leaving: .profile(codex.id), kind: .codex, readings: readings, at: now).isEmpty)
    }

    @Test func summaryNamesTheReportedWindowsShortestFirst() {
        let candidate = AccountSwitchCandidate(
            profile: AgentAccountProfile(kind: .claudeCode, name: "azur"),
            windows: [window("seven_day", 0.4), window("five_hour", 0.123), window("seven_day_opus", nil)]
        )

        #expect(candidate.summary == "azur: 5 hours 12%, Week 40%")
        #expect(AccountSwitchCandidate(profile: nil, windows: []).summary == "Default account")
        let spent = AccountSwitchCandidate(profile: nil, windows: [window("seven_day", 1)])
        #expect(spent.summary == "Default account: Week 100% (no room left)")
    }

    @Test func theNoteNamesTheBackgroundCommandsTheSwitchStops() {
        #expect(AccountSwitch.note(stoppingCommands: 0) == AccountSwitch.cacheNote)
        #expect(AccountSwitch.note(stoppingCommands: 1).hasPrefix("Continuing stops 1 background command still"))
        #expect(AccountSwitch.note(stoppingCommands: 2).hasPrefix("Continuing stops 2 background commands still"))
        #expect(AccountSwitch.note(stoppingCommands: 2).hasSuffix(AccountSwitch.cacheNote))
    }
}
