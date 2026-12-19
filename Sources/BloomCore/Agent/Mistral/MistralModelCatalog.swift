import Foundation

/// One model Vibe offers on a session, from the `model` entry of ACP `configOptions`.
///
/// Fetched, never hardcoded. The list is Mistral's remote catalog, fetched by Vibe with the
/// account's own credentials, and a signed out Vibe knows one model. A list in Bloom's source
/// would be wrong the week Mistral shipped a model, and could not know which ones an account is
/// allowed to run.
public struct MistralModel: Sendable, Hashable, Identifiable {
    /// The catalog alias, which is what `session/set_config_option` takes.
    public let id: String
    public let displayName: String
    /// The API model name behind the alias, which Vibe sends as the option's description.
    public let apiName: String
    public let isDefault: Bool
    public let thinkingLevels: [String]
    public let defaultThinking: String

    public init(
        id: String,
        displayName: String,
        apiName: String = "",
        isDefault: Bool = false,
        thinkingLevels: [String] = [],
        defaultThinking: String = ""
    ) {
        self.id = id
        self.displayName = displayName
        self.apiName = apiName
        self.isDefault = isDefault
        self.thinkingLevels = thinkingLevels
        self.defaultThinking = defaultThinking
    }

    public var agentModel: AgentModel {
        AgentModel(
            id: id,
            displayName: displayName,
            isDefault: isDefault,
            supportedEfforts: thinkingLevels.map { AgentModelEffort(id: $0, label: Self.label(for: $0)) },
            defaultEffort: defaultThinking
        )
    }

    /// Vibe capitalises the level for its own picker, which turns `xhigh` into "Xhigh".
    static func label(for level: String) -> String {
        switch level {
        case "xhigh": "Extra high"
        default: level.capitalizedFirst
        }
    }

    /// Only the current model's default level is on the wire: the `thinking` option's current
    /// value describes the model the session is on, and the others' defaults are not sent. An
    /// empty default lets `AgentModel.resolvedEffort` fall back to the first listed level.
    static func decodeList(_ option: JSONValue?, currentModelID: String, currentThinking: String = "") -> [MistralModel] {
        (option?["options"]?.arrayValue ?? []).compactMap { item in
            guard let id = item["value"]?.stringValue, !id.isEmpty else { return nil }
            let levels = (item["_meta"]?["thinking_levels"]?.arrayValue ?? []).compactMap(\.stringValue)
            let isCurrent = id == currentModelID
            return MistralModel(
                id: id,
                displayName: item["name"]?.stringValue ?? id,
                apiName: item["description"]?.stringValue ?? "",
                isDefault: isCurrent,
                thinkingLevels: levels,
                defaultThinking: isCurrent && levels.contains(currentThinking) ? currentThinking : ""
            )
        }
    }
}

/// The models Vibe offers, fetched once and kept.
///
/// Vibe has no model list in `initialize`, so a fetch opens a session in Bloom's scratch
/// directory, reads its `model` option and deletes the session again. `session/delete` on a live
/// session also removes its saved history, so listing models does not leave an empty
/// conversation in `vibe --resume`. A short-lived `vibe-acp` is spawned per fetch, so listing
/// models leaves no process behind between picker openings, and `AgentModelCache` keeps the
/// answer.
public actor MistralModelCatalog {
    private let cache: AgentModelCache<MistralModel>

    public var fetchCount: Int { get async { await cache.fetchCount } }

    public init(
        fetch: @escaping @Sendable () async throws -> [MistralModel],
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        cache = AgentModelCache(fetch: { MistralModelRank.ordered(try await fetch()) }, now: now)
    }

    public static func live(
        cwd: String = AgentScratchDirectory.current(),
        store: Store? = nil,
        makeClient: @escaping @Sendable (MistralClient.Configuration) -> MistralClient = MistralRunner.spawn
    ) -> MistralModelCatalog {
        MistralModelCatalog(fetch: {
            let stored = try await store?.setting(AgentCatalog.executablePathSettingKey(.mistral))
            let client = makeClient(MistralClient.Configuration(
                executable: AgentCatalog.executable(for: .mistral, override: stored),
                cwd: cwd
            ))
            defer { Task { await client.stop() } }
            try await client.start()
            do {
                let session = try await client.newSession(cwd: cwd)
                await client.deleteSession(session.id)
                return session.models
            } catch let error as MistralRPCError {
                // Signed out is the usual reason, and the menu should say how to fix it.
                throw MistralSessionRefusal(error)
            }
        })
    }

    public func models() async throws -> [MistralModel] {
        try await cache.models()
    }

    public func invalidate() async {
        await cache.invalidate()
    }

    public var lastKnown: [MistralModel] { get async { await cache.lastKnown } }
}
