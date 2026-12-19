import Testing
import Foundation
@testable import BloomCore

/// `session/new` as a live Vibe 3.2.7 answered it, trimmed: modes are the approval policies with
/// `accept-edits` the default, the model list is the `model` config option with each model's
/// thinking levels in `_meta`.
func mistralSessionResult(id: String? = "sess-1", currentModel: String = "mistral-large-4-0") -> JSONValue {
    var members: [String: JSONValue] = [
        "modes": .object([
            "currentModeId": .string("accept-edits"),
            "availableModes": .array([
                .object(["id": .string("ask"), "name": .string("Ask")]),
                .object(["id": .string("accept-edits"), "name": .string("Accept Edits")]),
                .object(["id": .string("smart-approve"), "name": .string("Smart Approve")]),
                .object(["id": .string("auto-approve"), "name": .string("Auto Approve")]),
            ]),
        ]),
        "configOptions": .array([
            .object([
                "id": .string("model"), "type": .string("select"), "category": .string("model"),
                "currentValue": .string(currentModel),
                "options": .array([
                    .object([
                        "value": .string("mistral-large-4-0"), "name": .string("Mistral Large 4"),
                        "description": .string("mistral-large-4-0"),
                        "_meta": .object(["thinking_levels": .array([.string("low"), .string("medium"), .string("high")])]),
                    ]),
                    .object([
                        "value": .string("devstral-small"), "name": .string("Devstral Small"),
                        "description": .string("devstral-small-latest"),
                        "_meta": .object(["thinking_levels": .array([])]),
                    ]),
                ]),
            ]),
            .object([
                "id": .string("thinking"), "type": .string("select"), "category": .string("thought_level"),
                "currentValue": .string("high"),
                "options": .array([.object(["value": .string("high"), "name": .string("High")])]),
            ]),
        ]),
    ]
    if let id { members["sessionId"] = .string(id) }
    return .object(members)
}

@Suite("Mistral client")
struct MistralClientTests {
    @Test("launch is vibe-acp with no arguments, and leaves the environment alone without a profile")
    func launchShape() {
        let launch = MistralClient.launch(MistralClient.Configuration(
            cwd: "/tmp/w", environment: ["MISTRAL_API_KEY": "sentinel"]
        ))
        #expect(launch.executable == "vibe-acp")
        #expect(launch.arguments.isEmpty)
        #expect(launch.cwd == "/tmp/w")
        #expect(launch.environment["VIBE_HOME"] == nil)
        #expect(launch.environment["MISTRAL_API_KEY"] == "sentinel")
    }

    @Test("an account profile moves VIBE_HOME and drops the shell's API key")
    func profileEnvironment() {
        let launch = MistralClient.launch(MistralClient.Configuration(
            cwd: "/tmp/w", vibeHome: "/tmp/profile", environment: ["MISTRAL_API_KEY": "sentinel"]
        ))
        #expect(launch.environment["VIBE_HOME"] == "/tmp/profile")
        #expect(launch.environment["MISTRAL_API_KEY"] == nil)
        #expect(AgentAccountEnvironment.shellArguments(kind: .mistral, home: "/tmp/profile")
            == ["-u", "MISTRAL_API_KEY", "VIBE_HOME=/tmp/profile"])
    }

    @Test("the handshake sends no initialized notification, and session/new decodes models and modes")
    func handshakeAndNewSession() async throws {
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object(["protocolVersion": .integer(1)]))
        box.reply(to: "session/new", with: mistralSessionResult())
        let client = MistralClient(
            configuration: MistralClient.Configuration(cwd: "/tmp/w", environment: [:]),
            makeProcess: box.factory
        )
        try await client.start()
        let session = try await client.newSession(cwd: "/tmp/w")
        #expect(session.id == "sess-1")
        #expect(session.currentModelID == "mistral-large-4-0")
        #expect(session.currentThinking == "high")
        #expect(session.currentModeID == "accept-edits")
        #expect(session.modeIDs == ["ask", "accept-edits", "smart-approve", "auto-approve"])
        #expect(session.models.map(\.id) == ["mistral-large-4-0", "devstral-small"])
        let large = try #require(session.models.first)
        #expect(large.isDefault)
        #expect(large.thinkingLevels == ["low", "medium", "high"])
        #expect(large.defaultThinking == "high")
        #expect(session.models[1].defaultThinking.isEmpty)
        #expect(box.process.sentMethods.contains("initialize"))
        #expect(!box.process.sentMethods.contains("initialized"))
        await client.stop()
    }

    @Test("a config option goes as a plain string, not Grok's object")
    func configOptionShape() async throws {
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object([:]))
        box.reply(to: "session/set_config_option", with: .object([:]))
        let client = MistralClient(
            configuration: MistralClient.Configuration(cwd: "/tmp/w", environment: [:]),
            makeProcess: box.factory
        )
        try await client.start()
        try await client.setConfigOption(sessionID: "s", configID: "model", value: "devstral-small")
        let sent = try #require(box.process.stdin.compactMap(JSONValue.parse).first {
            $0["method"]?.stringValue == "session/set_config_option"
        })
        #expect(sent["params"]?["value"]?.stringValue == "devstral-small")
        #expect(sent["params"]?["configId"]?.stringValue == "model")
        await client.stop()
    }

    @Test("resume keeps the id it asked for, because Vibe's reply carries none")
    func resumeKeepsTheID() async throws {
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object([:]))
        box.reply(to: "session/resume", with: mistralSessionResult(id: nil))
        let client = MistralClient(
            configuration: MistralClient.Configuration(cwd: "/tmp/w", environment: [:]),
            makeProcess: box.factory
        )
        try await client.start()
        let session = try await client.resumeSession("sess-old")
        #expect(session.id == "sess-old")
        #expect(session.models.count == 2)
        await client.stop()
    }

    @Test("beginPrompt throws once the connection has closed")
    func beginPromptThrowsAfterClose() async throws {
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object([:]))
        let client = MistralClient(
            configuration: MistralClient.Configuration(cwd: "/tmp/w", environment: [:]),
            makeProcess: box.factory
        )
        try await client.start()
        await client.stop()
        await #expect(throws: MistralClientError.self) {
            _ = try await client.beginPrompt(sessionID: "sess-1", text: "hello")
        }
    }
}

@Suite("Mistral models")
struct MistralModelTests {
    @Test("the account's default leads and the catalog's order is otherwise kept")
    func order() {
        let models = [
            MistralModel(id: "devstral-small", displayName: "Devstral Small"),
            MistralModel(id: "mistral-large-4-0", displayName: "Mistral Large 4", isDefault: true),
            MistralModel(id: "codestral-2", displayName: "Codestral"),
        ]
        #expect(MistralModelRank.ordered(models).map(\.id) == ["mistral-large-4-0", "devstral-small", "codestral-2"])
    }

    @Test("Mistral's families are recognised and nobody else's are")
    func recognition() {
        #expect(MistralModelRank.recognises("mistral-large-4-0"))
        #expect(MistralModelRank.recognises("Devstral-Small"))
        #expect(MistralModelRank.recognises("magistral-medium-latest"))
        #expect(!MistralModelRank.recognises("grok-4.6"))
        #expect(!MistralModelRank.recognises("gpt-5.6-sol"))
        #expect(!MistralModelRank.recognises("opus"))
        #expect(!MistralModelRank.recognises("mistralish"))
        #expect(ModelIdentifier.resolve("mistral-large-4-0").kind == .mistral)
        #expect(ModelIdentifier.resolve("mistral:devstral-small") == ModelIdentifier(
            model: "devstral-small", kind: .mistral, namesBackend: true
        ))
    }

    @Test("thinking levels become efforts, with xhigh spelt out")
    func efforts() {
        let model = MistralModel(
            id: "m", displayName: "M", thinkingLevels: ["off", "high", "xhigh"], defaultThinking: "high"
        ).agentModel
        #expect(model.supportedEfforts.map(\.label) == ["Off", "High", "Extra high"])
        #expect(model.resolvedEffort(preferring: "max") == "high")
    }

    @Test("Bloom's permission rows land on Vibe's policies, and Auto falls back to ask when hidden")
    func modes() {
        let all = ["ask", "accept-edits", "smart-approve", "auto-approve"]
        #expect(MistralMode.id(for: .auto, available: all) == "smart-approve")
        #expect(MistralMode.id(for: .acceptEdits, available: all) == "accept-edits")
        #expect(MistralMode.id(for: .bypassPermissions, available: all) == "auto-approve")
        #expect(MistralMode.id(for: .plan, available: all) == "ask")
        #expect(MistralMode.id(for: .auto, available: ["ask", "accept-edits", "auto-approve"]) == "ask")
    }
}

private actor MistralModelFetch {
    var attempts = 0

    func fetch() throws -> [MistralModel] {
        attempts += 1
        if attempts == 1 { throw MistralClientError.notInitialized }
        return [MistralModel(id: "mistral-large-4-0", displayName: "Mistral Large 4")]
    }
}

@Suite(.scratchDirectory)
struct MistralModelCatalogTests {
    @Test("a failed discovery is retried and the successful result is cached")
    func retryAfterFailure() async throws {
        let source = MistralModelFetch()
        let catalog = MistralModelCatalog(fetch: { try await source.fetch() })
        await #expect(throws: MistralClientError.notInitialized) {
            try await catalog.models()
        }
        let models = try await catalog.models()
        let cached = try await catalog.models()
        #expect(models.map(\.id) == ["mistral-large-4-0"])
        #expect(cached == models)
        #expect(await source.attempts == 2)
    }

    @Test("discovery opens a session, reads its models and deletes it again")
    func discoveryDeletesItsSession() async throws {
        let store = try makeTestStore("mistral-catalog")
        let key = AgentCatalog.executablePathSettingKey(.mistral)
        try await store.setSetting(key, "/tmp/custom vibe-acp")
        let box = ProcessBox()
        box.reply(to: "initialize", with: .object([:]))
        box.reply(to: "session/new", with: mistralSessionResult())
        box.reply(to: "session/delete", with: .object([:]))
        let catalog = MistralModelCatalog.live(cwd: "/tmp/w", store: store, makeClient: { configuration in
            MistralClient(configuration: configuration, makeProcess: box.factory)
        })
        let models = try await catalog.models()
        #expect(models.map(\.id) == ["mistral-large-4-0", "devstral-small"])
        #expect(box.process.launch.executable == "/tmp/custom vibe-acp")
        #expect(box.process.sentMethods.contains("session/delete"))
    }
}
