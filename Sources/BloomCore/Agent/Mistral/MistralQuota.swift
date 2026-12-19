import Foundation

/// Mistral Vibe's allowance, for the usage panel and the menu bar, in the shape the other two
/// providers already report in.
///
/// Vibe publishes one window: the **monthly** Vibe Code allowance, as `budget.usagePercentage`
/// (a percentage, 0 to 100) and `budget.resetAt` in `_account/read`. Measured against 3.2.7 on
/// 2026-12-19 on a Pro account: `{"usagePercentage":0.0047,"resetAt":"2026-12-23T00:00:00Z",
/// "paygEnabled":false}`. It is keyed `monthly` and starred by default, the way Claude Code's
/// session and week and Codex's are, because it is the one wall a Vibe account hits: at 100 Vibe
/// pauses Vibe Code until the reset, unless pay-as-you-go is on.
///
/// The answer travels as `{"mistral": {"account": …}}`, so `AgentQuotaAdapters` and
/// `AgentAccountReader` recognise it by shape the way they recognise Codex's `codex` envelope.
/// The account's `apiKey` field is dropped before it is wrapped, so it is never in a payload.
public struct MistralQuotaSource: AgentQuotaSource {
    public static let provider = AgentKind.mistral

    private let cwd: String
    private let environment: [String: String]
    private let makeClient: @Sendable (MistralClient.Configuration) -> MistralClient

    public init(
        cwd: String = AgentScratchDirectory.current(),
        environment: [String: String] = Shell.environment(),
        makeClient: @escaping @Sendable (MistralClient.Configuration) -> MistralClient = MistralRunner.spawn
    ) {
        self.cwd = cwd
        self.environment = environment
        self.makeClient = makeClient
    }

    /// Nothing is started when the home says Vibe is not signed in: a signed out `vibe-acp` only
    /// refuses the session, two seconds later, every minute, for everybody who never installed it.
    public func read() async -> Data? {
        let home = environment["VIBE_HOME"].map { ($0 as NSString).expandingTildeInPath }
            ?? AgentCatalog.mistralHome
        let apiKeyIsSet = !(environment["MISTRAL_API_KEY"] ?? "").isEmpty
        guard apiKeyIsSet || !AgentCatalog.readMistralAuth(home: home).isEmpty else { return nil }
        let configuration = MistralClient.Configuration(cwd: cwd, environment: environment)
        guard let answers = await MistralAccount.ask(configuration, makeClient: makeClient),
              let account = answers.account else { return nil }
        return Self.payload(account: account)
    }

    static func payload(account: JSONValue) -> Data? {
        var members = account.objectValue ?? [:]
        members.removeValue(forKey: "apiKey")
        let wrapped = JSONValue.object(["mistral": .object(["account": .object(members)])])
        return Data(wrapped.compactJSON.utf8)
    }
}

public enum MistralQuotaAdapter: AgentQuotaAdapter {
    public static let provider = AgentKind.mistral

    public static let monthly = QuotaWindow(key: "monthly", label: "Monthly")

    public static func quotas(from line: JSONValue, at now: Date) -> [AgentQuota] {
        guard let budget = line["mistral"]?["account"]?["budget"],
              let percentage = budget["usagePercentage"]?.doubleValue else { return [] }
        return [AgentQuota(
            provider: .mistral,
            window: monthly,
            measure: .fraction(min(max(percentage / 100, 0), 1)),
            resetsAt: budget["resetAt"]?.stringValue.flatMap(MistralAccount.parseDate),
            observedAt: now
        )]
    }
}

extension AgentAccountReader {
    /// The plan as Vibe titles it ("Pro"), shown beside the provider's name.
    static func mistral(_ line: JSONValue, at now: Date) -> AgentAccount? {
        guard let account = line["mistral"]?["account"] else { return nil }
        let plan = account["plan"]?["title"]?.stringValue ?? account["plan"]?["name"]?.stringValue
        return AgentAccount(provider: .mistral, plan: plan?.isEmpty == false ? plan : nil, observedAt: now)
    }
}
