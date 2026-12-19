import Foundation

/// Who Vibe is signed in as, and how much of the plan's allowance is used, as Vibe itself says.
///
/// No file holds this. The browser sign-in's tokens live in the keychain (on this Mac there was no
/// `oidc_tokens.sealed.json` at all after signing in), so the only honest source is Vibe, asked
/// over ACP: `_identity/read` and `_account/read` are extension methods on a live session.
/// Measured against 3.2.7 on 2026-12-19:
///
/// ```
/// _identity/read → {"id","email","firstName","lastName","workspace":{"id","name"},"organization":{"id","name"}}
/// _account/read  → {"status":"ready","plan":{"kind":"chat","name":"INDIVIDUAL","title":"Pro"},
///                   "apiKey":null,"budget":{"usagePercentage":0.0047,"resetAt":"…Z","paygEnabled":false},…}
/// ```
///
/// `usagePercentage` is a percentage of the monthly Vibe Code allowance, not a fraction: Vibe's
/// own status line rounds it and prints "N% used", and pauses Vibe Code at 100 unless
/// pay-as-you-go is on. **`apiKey` is never read.** It is the one secret in either answer, and the
/// decoder below names the fields it keeps rather than copying the object.
public struct MistralAccount: Sendable, Hashable {
    public var email: String?
    public var name: String?
    public var organisation: String?
    public var plan: String?
    public var usagePercent: Double?
    public var resetsAt: Date?
    public var payAsYouGo: Bool

    public init(
        email: String? = nil, name: String? = nil, organisation: String? = nil, plan: String? = nil,
        usagePercent: Double? = nil, resetsAt: Date? = nil, payAsYouGo: Bool = false
    ) {
        self.email = email
        self.name = name
        self.organisation = organisation
        self.plan = plan
        self.usagePercent = usagePercent
        self.resetsAt = resetsAt
        self.payAsYouGo = payAsYouGo
    }

    public static func decode(identity: JSONValue?, account: JSONValue?) -> MistralAccount {
        let first = identity?["firstName"]?.stringValue ?? ""
        let last = identity?["lastName"]?.stringValue ?? ""
        let name = [first, last].filter { !$0.isEmpty }.joined(separator: " ")
        let budget = account?["budget"]
        return MistralAccount(
            email: nonEmpty(identity?["email"]?.stringValue),
            name: nonEmpty(name),
            organisation: nonEmpty(identity?["organization"]?["name"]?.stringValue
                ?? account?["organizationName"]?.stringValue),
            plan: nonEmpty(account?["plan"]?["title"]?.stringValue ?? account?["plan"]?["name"]?.stringValue),
            usagePercent: budget?["usagePercentage"]?.doubleValue,
            resetsAt: budget?["resetAt"]?.stringValue.flatMap(parseDate),
            payAsYouGo: budget?["paygEnabled"]?.boolValue ?? false
        )
    }

    /// "12% used, resets 23 Dec", in Vibe's own wording of its allowance.
    public func allowanceSentence(calendar: Calendar = .current) -> String? {
        guard let usagePercent else { return nil }
        var sentence = "\(Int(usagePercent.rounded()))% used"
        if let resetsAt {
            let day = calendar.component(.day, from: resetsAt)
            let month = calendar.shortMonthSymbols[calendar.component(.month, from: resetsAt) - 1]
            sentence += ", resets \(day) \(month)"
        }
        if payAsYouGo { sentence += ", pay-as-you-go past 100%" }
        return sentence
    }

    /// Who is signed in, for Settings. Nil when Vibe could not be asked, which Settings shows as
    /// "unknown" rather than as an error.
    public static func read(
        executable: String,
        cwd: String = AgentScratchDirectory.current(),
        makeClient: @escaping @Sendable (MistralClient.Configuration) -> MistralClient = MistralRunner.spawn
    ) async -> MistralAccount? {
        let configuration = MistralClient.Configuration(executable: executable, cwd: cwd)
        guard let answers = await ask(configuration, makeClient: makeClient) else { return nil }
        return decode(identity: answers.identity, account: answers.account)
    }

    /// Asks a short-lived `vibe-acp`: a session in the configuration's directory, the two reads,
    /// and the session deleted again so nothing is left in `vibe --resume`. Shared by Settings and
    /// `MistralQuotaSource`, so the account and the allowance are one way of asking.
    ///
    /// The cap is on a process that never answers, not a measurement: the reads took 0.2 seconds
    /// once the session was open, and opening one took about two.
    static func ask(
        _ configuration: MistralClient.Configuration,
        makeClient: @Sendable (MistralClient.Configuration) -> MistralClient
    ) async -> (identity: JSONValue?, account: JSONValue?)? {
        let client = makeClient(configuration)
        defer { Task { await client.stop() } }
        do {
            try await client.start()
            let session = try await client.newSession(cwd: configuration.cwd)
            let params = JSONValue.object(["sessionId": .string(session.id)])
            let identity = try? await client.send("_identity/read", params: params, timeout: .seconds(30))
            let account = try? await client.send("_account/read", params: params, timeout: .seconds(30))
            await client.deleteSession(session.id)
            guard identity != nil || account != nil else { return nil }
            return (identity, account)
        } catch {
            return nil
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
