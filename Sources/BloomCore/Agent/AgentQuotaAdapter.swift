import Foundation

/// Turns one provider's rate limit payload into `AgentQuota` values, and nothing else.
///
/// **This is the seam a third provider is added at.** Write a type conforming to this, return the
/// windows that provider publishes, return an empty array for a payload that is not yours, and add
/// the type to `AgentQuotaAdapters.all`. Nothing else in Bloom changes: the store is keyed by
/// provider and window key, the board groups by `AgentKind`, and the panel draws whatever it is
/// given. A provider that publishes no allowance at all needs no adapter and is not an error; two
/// of the CLIs Bloom detects are exactly that, and they contribute nothing rather than
/// contributing a row that says "unknown".
public protocol AgentQuotaAdapter: Sendable {
    static var provider: AgentKind { get }

    /// The windows carried by one `rate_limit_event` line, or nothing when the line is another
    /// provider's. `now` is passed in rather than read, so the tests are not racing a clock.
    static func quotas(from line: JSONValue, at now: Date) -> [AgentQuota]
}

/// Every adapter Bloom has, and the one call the app makes.
public enum AgentQuotaAdapters {
    /// Order does not matter: each adapter recognises its own payload and declines the rest.
    public static let all: [any AgentQuotaAdapter.Type] = [
        ClaudeCodeQuotaAdapter.self,
        ClaudeCodeUsageAdapter.self,
        CodexQuotaAdapter.self,
        MistralQuotaAdapter.self,
    ]

    /// Reads a `rate_limit_event` line from any backend.
    ///
    /// Dispatch is on the shape of the payload rather than on which session it arrived from,
    /// because `CodexTranslation.rateLimitLine` already re-wraps Codex's own event as a
    /// `rate_limit_event` with the original nested under `codex`. One reader therefore handles
    /// both runners without either of them having to say who they are, and a line neither adapter
    /// recognises produces no rows instead of an error.
    public static func quotas(fromRateLimitEvent data: Data, at now: Date = Date()) -> [AgentQuota] {
        guard let line = JSONValue.parse(data) else { return [] }
        return all.flatMap { $0.quotas(from: line, at: now) }
    }
}

/// Claude Code's `rate_limit_event`.
///
/// Measured against the real binary on 23 August 2026, one turn of `claude -p --output-format
/// stream-json --model haiku`, which produced exactly this:
///
/// ```json
/// {"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1787508600,
///  "rateLimitType":"five_hour","overageStatus":"rejected",
///  "overageDisabledReason":"org_level_disabled","isUsingOverage":false},"uuid":"...","session_id":"..."}
/// ```
///
/// and against `Tests/fixtures/session-basic.jsonl`, recorded earlier on a busier account:
///
/// ```json
/// {"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","resetsAt":1787122800,
///  "rateLimitType":"seven_day","utilization":0.77,"isUsingOverage":false,"surpassedThreshold":0.75}}
/// ```
///
/// Three things follow from that pair, and all three shaped the model.
///
/// **One window per event.** The line names a single `rateLimitType`. There is no array and no
/// second window, so what Bloom knows is whatever has been mentioned since the last reset, which
/// is why the store keys on the window rather than replacing a provider's whole record.
///
/// **`utilization` is absent below the warning threshold.** The first payload has no usage figure
/// at all; the second has one and a `surpassedThreshold` of 0.75 next to it. So the number arrives
/// only once the account is near the wall. That is stored as `.unknown`, never as zero.
///
/// **There is no monthly window.** `five_hour` and `seven_day` are what this protocol emits. Bloom
/// shows those two and says nothing about a month, because a month is not a thing Claude Code
/// reports.
public enum ClaudeCodeQuotaAdapter: AgentQuotaAdapter {
    public static let provider = AgentKind.claudeCode

    public static func quotas(from line: JSONValue, at now: Date) -> [AgentQuota] {
        guard let info = line["rate_limit_info"], let type = info["rateLimitType"]?.stringValue else {
            return []
        }
        // `rejected` is the wall itself: the event that comes with a turn the account could not
        // pay for, read out of a real session as `"status":"rejected"` beside a 429. With no
        // figure beside it, it is still a figure: the window is spent, and `LimitResume` waits on
        // exactly that.
        let stated = info["utilization"]?.doubleValue
        let rejected = info["status"]?.stringValue == "rejected"
        let measure: QuotaMeasure = stated.map { .fraction(rejected ? max($0, 1) : $0) }
            ?? (rejected ? .fraction(1) : .unknown)
        return [AgentQuota(
            provider: provider,
            window: .named(type),
            measure: measure,
            resetsAt: info["resetsAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0) },
            observedAt: now
        )]
    }
}

/// Codex's `account/rateLimits/updated`, as re-wrapped by `CodexTranslation.rateLimitLine`.
///
/// Measured, and recorded in `Tests/fixtures/codex-turn.ndjson`:
///
/// ```json
/// {"rateLimits":{"limitId":"codex","limitName":null,
///  "primary":{"usedPercent":6,"windowDurationMins":10080,"resetsAt":1787298966},
///  "secondary":null,"credits":{"hasCredits":false,"unlimited":false,"balance":"0"},
///  "individualLimit":null,"spendControlReached":null,"planType":"prolite",
///  "rateLimitReachedType":null}}
/// ```
///
/// Better information than Claude's in two ways and worse in one. Better: the usage percentage is
/// always there rather than only near the wall, and the window arrives as a **length in minutes**
/// so nothing has to be inferred from a name. Worse: the windows are called `primary` and
/// `secondary` and nothing more, so the key stored is that word and the label comes from the
/// duration. `secondary` is null on this account, which is why one window shows rather than two;
/// a null slot is skipped rather than stored as an empty one.
///
/// `credits` and `planType` are not windows, so they are not read here: they have no reset time
/// and nothing to fill a meter against. `AgentAccountReader` reads them from the same bytes.
public enum CodexQuotaAdapter: AgentQuotaAdapter {
    public static let provider = AgentKind.codex

    public static func quotas(from line: JSONValue, at now: Date) -> [AgentQuota] {
        // `CodexClient` hands the whole notification through, so the limits sit under `params` on
        // the wire and under neither key once `CodexTranslation` has unwrapped it. Both spellings
        // are read because the fixtures carry the first and the runner produces the second.
        let codex = line["codex"] ?? line
        let body = codex["params"] ?? codex["result"] ?? codex
        guard let limits = body["rateLimits"] else { return [] }
        return windows(in: limits, keyPrefix: "", nameSuffix: nil, at: now)
            + extraLimits(in: body, besides: limits["limitId"]?.stringValue ?? "codex", at: now)
    }

    /// The limits Codex lists beside its own, which is where a model with an allowance of its own
    /// sits: `rateLimitsByLimitId.codex_bengalfox`, named "GPT-5.3-Codex-Spark", with a five hour
    /// and a weekly window of its own. They were read and dropped along with the rest of the
    /// answer's extras; OpenUsage shows them as "Spark" and "Spark Weekly", behind the caret.
    ///
    /// Keyed `<limit id>.<slot>` so they cannot collide with the account's own `primary`, and so
    /// `UsageCatalogue` can tell which limit a row belongs to. The limit's own entry in the map is
    /// the snapshot already read above and is skipped.
    static func extraLimits(in body: JSONValue, besides ownID: String, at now: Date) -> [AgentQuota] {
        let extras = body["rateLimitsByLimitId"]?.objectValue ?? [:]
        return extras.keys.sorted().filter { $0 != ownID }.flatMap { limitID -> [AgentQuota] in
            guard let snapshot = extras[limitID], !snapshot.isNull else { return [] }
            let name = snapshot["limitName"]?.stringValue
                .flatMap { $0.split(separator: "-").last.map(String.init) }
                ?? QuotaWindow.humanised(limitID)
            return windows(in: snapshot, keyPrefix: "\(limitID).", nameSuffix: name, at: now)
        }
    }

    static func windows(in limits: JSONValue, keyPrefix: String, nameSuffix: String?, at now: Date) -> [AgentQuota] {
        ["primary", "secondary"].compactMap { slot in
            guard let window = limits[slot] else { return nil }
            // Only `usedPercent` is required on Codex's own `RateLimitWindow`. A rolling update
            // carrying a percentage and neither a length nor a reset time used to be declined
            // here, which threw away the one number this panel exists to show. It is now a row
            // with the length missing, and `QuotaMerge` puts back the length the last full
            // snapshot gave. A row that has never had a snapshot behind it reads as a window with
            // no stated length, which is the truth.
            let minutes = window["windowDurationMins"]?.doubleValue.flatMap { $0 > 0 ? $0 : nil }
            let measure: QuotaMeasure = window["usedPercent"]?.doubleValue
                .map { .fraction($0 / 100) } ?? .unknown
            var shape = minutes.map { QuotaWindow.lasting($0 * 60, key: keyPrefix + slot) }
                ?? QuotaWindow(key: keyPrefix + slot, label: QuotaWindow.humanised(slot))
            if let nameSuffix { shape.label += " (\(nameSuffix))" }
            return AgentQuota(
                provider: provider,
                window: shape,
                measure: measure,
                resetsAt: window["resetsAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0) },
                observedAt: now
            )
        }
    }
}

/// Claude Code's answer to a `get_usage` control request, which is the same account's allowances
/// stated all at once instead of one window per turn.
///
/// Measured against 2.1.241 on 23 August 2026. The CLI's own schema for the payload, lifted out of
/// the binary rather than guessed, is:
///
/// ```
/// session: { total_cost_usd, total_api_duration_ms, total_duration_ms, ... }
/// subscription_type: string | null
/// rate_limits_available: boolean   // false for an API key, Bedrock, Vertex, or a missing scope
/// rate_limits: {                   // null when the above is false
///   five_hour?:            { utilization: number|null, resets_at: string|null } | null
///   seven_day?:            ...
///   seven_day_oauth_apps?: ...
///   seven_day_opus?:       ...
///   seven_day_sonnet?:     ...
///   model_scoped?: [{ display_name, utilization, resets_at }]
///   extra_usage?:  { is_enabled, monthly_limit, used_credits, utilization, currency }
/// } | null
/// ```
///
/// **Three differences from `rate_limit_event`, and every one of them has bitten something.**
/// `utilization` here is a percentage from 0 to 100, where the notification sends a fraction from
/// 0 to 1, so a five hour window at three quarters is `75` on this wire and `0.75` on the other.
/// `resets_at` is an ISO 8601 string where the notification sends unix seconds. And this answer
/// names five windows where the notification names one, which is the entire point: `five_hour` and
/// `seven_day` are what a turn happens to mention, and the other three exist all along.
///
/// The keys are kept exactly as the CLI spells them, which is what makes an answer and a
/// notification land on the same row rather than on two rows describing one window.
///
/// **`model_scoped` and `extra_usage` were read and dropped, and dropping the first one was the
/// bug this whole panel had.** Measured against the owner's own Max account on 24 August 2026, the
/// answer carried `five_hour` at 4 percent, `seven_day` at 60, and
/// `model_scoped: [{display_name: "Fable", utilization: 71, resets_at: <the weekly's own reset>}]`.
/// The panel led with 60 percent while the wall the account would actually hit stood at 71, because
/// the row that said so never got past this file. On a plan with model scoped weeklies those are
/// the limits that bite, so they are rows now.
///
/// `extra_usage` is money rather than a window and it is still not a wallet: it is the thing that
/// starts being spent the moment a window is spent, with a ceiling of its own, and an account that
/// has switched it on has a second wall worth the same row. It appears only when `is_enabled` is
/// true, so an account without it, which is this one, sees exactly what it saw before.
///
/// **`rate_limits_available: false` is not an error and not a zero.** It is an account that has no
/// plan limits to report, which is every API key, Bedrock and Vertex session. No rows are produced
/// and nothing is written, so the panel keeps saying nothing rather than drawing an empty bar.
public enum ClaudeCodeUsageAdapter: AgentQuotaAdapter {
    public static let provider = AgentKind.claudeCode

    /// The five windows the CLI's schema names, in the order the panel would sort them anyway.
    /// Read from a list rather than by walking the object's keys so a field that arrives later
    /// with a shape nobody has seen cannot become a row nobody can label.
    static let windowKeys = [
        "five_hour", "seven_day", "seven_day_opus", "seven_day_sonnet", "seven_day_oauth_apps",
    ]

    public static func quotas(from line: JSONValue, at now: Date) -> [AgentQuota] {
        // Both spellings, for the same reason `CodexQuotaAdapter` reads two: the source hands the
        // control response's inner payload straight through, and a recorded fixture keeps the
        // whole envelope.
        let payload = line["response"]?["response"] ?? line
        guard payload["rate_limits_available"]?.boolValue == true,
              let limits = payload["rate_limits"]
        else { return [] }

        // A key whose value is JSON null reads as a missing key (see `JSONValue`'s subscript), and
        // that is why this account shows two Claude rows rather than five: `seven_day_opus`,
        // `seven_day_sonnet` and `seven_day_oauth_apps` all came back null. A null window is a
        // window the plan does not have, which is not the same as one it has and has not measured,
        // and it is right that it produces no row at all.
        let named: [AgentQuota] = windowKeys.compactMap { key in
            guard let window = limits[key] else { return nil }
            // A window the account has but has not used yet arrives with a null utilization, which
            // is `.unknown` and not zero, exactly as it is on the notification path.
            let measure: QuotaMeasure = window["utilization"]?.doubleValue
                .map { .fraction($0 / 100) } ?? .unknown
            return AgentQuota(
                provider: provider,
                window: .named(key),
                measure: measure,
                resetsAt: window["resets_at"]?.stringValue.flatMap(Self.date(fromISO:)),
                observedAt: now
            )
        }

        return named + modelScoped(in: limits, at: now) + extraUsage(in: limits, at: now)
    }

    /// The weekly windows that count one model rather than everything.
    ///
    /// **A week, and that is measured rather than assumed.** The entry carries no length of its
    /// own, but the CLI's own parallel `limits` array gives the same figure as
    /// `{"kind":"weekly_scoped","group":"weekly"}`, and its `resets_at` matched `seven_day`'s to
    /// the microsecond on the account this was read from. A stated length is what lets the row be
    /// sorted and paced; getting it wrong would cost the pace sentence and the ordering, never the
    /// percentage.
    ///
    /// The key has to be stable across polls, because it is what `Store.recordQuotas` upserts on
    /// and what `QuotaMerge` matches a later report against, and it has to not collide with the
    /// plain `seven_day`. The display name normalised into the provider's own naming style is both.
    /// The label keeps the name exactly as the provider spelled it, capitals included, because it
    /// is a product name and not a word.
    static func modelScoped(in limits: JSONValue, at now: Date) -> [AgentQuota] {
        (limits["model_scoped"]?.arrayValue ?? []).compactMap { entry in
            guard let name = entry["display_name"]?.stringValue, !name.isEmpty else { return nil }
            let measure: QuotaMeasure = entry["utilization"]?.doubleValue
                .map { .fraction($0 / 100) } ?? .unknown
            return AgentQuota(
                provider: provider,
                window: QuotaWindow(
                    key: "seven_day_model_\(slug(name))",
                    label: "Week (\(name))",
                    duration: 604_800
                ),
                measure: measure,
                resetsAt: entry["resets_at"]?.stringValue.flatMap(Self.date(fromISO:)),
                observedAt: now
            )
        }
    }

    /// A display name as a key: lowercased, and anything that is not a letter or a digit as an
    /// underscore, so "Claude Opus 4.5" and "claude_opus_4_5" cannot become two rows for one
    /// window if the provider ever restyles its own labels.
    static func slug(_ name: String) -> String {
        String(name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" })
    }

    /// What the account is allowed to spend once the windows are spent.
    ///
    /// Only when it is switched on. `is_enabled: false` comes with a null limit, null credits and a
    /// null utilization, and a row saying nothing about nothing is worse than no row.
    ///
    /// It has no reset time and no length, which is true rather than missing: this is a balance
    /// against a monthly ceiling and the provider states neither a turnover instant nor a window.
    /// `QuotaBoard` sorts a window of unknown length last and `QuotaPace` declines to pace it, both
    /// of which are the right answers for a row that is money.
    ///
    /// **Both amounts arrive in minor units.** The CLI's own names for them are `usedCents` and
    /// `spendLimitCents`, and they were read as whole pounds until a user on a £20.00 ceiling who
    /// had spent £18.56 was told "£1,856.00 of £2,000.00". `utilization` agreed either way, which is
    /// why the fraction looked right and nothing caught it.
    static func extraUsage(in limits: JSONValue, at now: Date) -> [AgentQuota] {
        guard let extra = limits["extra_usage"], extra["is_enabled"]?.boolValue == true else {
            return []
        }
        let currency = (extra["currency"]?.stringValue ?? "USD").uppercased()
        let used = extra["used_credits"]?.doubleValue.map { majorUnits($0, currency: currency) }
        let limit = extra["monthly_limit"]?.doubleValue.map { majorUnits($0, currency: currency) }
        let measure: QuotaMeasure
        if let used {
            // The amounts when they are there, because "$17.20 of $50.00" is a thing somebody can
            // act on and "34%" of an unnamed sum is not.
            measure = .counted(used: used, limit: limit, unit: currency)
        } else if let utilization = extra["utilization"]?.doubleValue {
            measure = .fraction(utilization / 100)
        } else {
            measure = .unknown
        }
        return [AgentQuota(
            provider: provider,
            window: .extraUsage,
            measure: measure,
            resetsAt: nil,
            observedAt: now
        )]
    }

    /// The currencies the CLI prints without dividing, because they have no minor unit. The list
    /// is the CLI's own rather than `NumberFormatter`'s fraction digits, so Bloom and `/usage`
    /// cannot disagree about one amount.
    static let zeroDecimalCurrencies: Set<String> = ["JPY", "KRW", "VND"]

    static func majorUnits(_ minor: Double, currency: String) -> Double {
        zeroDecimalCurrencies.contains(currency) ? minor : minor / 100
    }

    /// ISO 8601, with and without fractional seconds, because a timestamp that gains milliseconds
    /// in a later build must not silently stop parsing and take a window's reset time with it.
    static func date(fromISO text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }
}
