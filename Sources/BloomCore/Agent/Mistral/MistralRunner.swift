import Foundation
import Synchronization

/// Supervises one `vibe-acp` connection for one Bloom chat.
///
/// `GrokRunner`'s shape, copied rather than shared: a long lived process, the session id
/// persisted the moment it arrives so a restarted app can resume, every event written to the
/// store before it reaches the UI, and the same permission bookkeeping. Copied, like the wire
/// types beneath it, so that either backend can change with the CLI it drives without moving
/// the other.
///
/// What is Vibe's own:
///
///   * **Settings are applied after the session opens**, because that is where Vibe says what
///     it has. The approval policy goes by `session/set_mode`, model and thinking level by
///     `session/set_config_option`, and each is sent only when it differs from what the session
///     reported, so a resumed chat on its own model costs no round trip.
///   * **A permission request names its call by id only**, so the ask is built from the call
///     the turn already announced. See `MistralTranslation.call(answering:)`.
///   * **A refused session reads as a sentence.** Signed out, `session/new` answers ACP's
///     `-32000`, and the user is told to sign in rather than shown an RPC error.
public actor MistralRunner: SessionRunner {
    public nonisolated let agentKind = AgentKind.mistral
    public nonisolated let workspacePath: String
    public nonisolated let sessionID: SessionID

    private let store: Store
    private let makeClient: @Sendable (MistralClient.Configuration) -> MistralClient
    private let accountHome: String?

    private var session: Session
    private var client: MistralClient?
    private var pumpTask: Task<Void, Never>?
    private var translation: MistralTranslation
    private var vibeSessionID: String?
    /// Invalidates in-flight pump events when the client is replaced. A late `.closed` from a
    /// dead process must not drop the replacement.
    private var connectionGeneration: UInt64 = 0
    private var permissionConnectionID = UUID()

    private let grants: SessionGrants
    private var wireModel: String { ModelIdentifier.resolve(session.model).model }

    private struct Approval {
        let request: MistralPermissionRequest
        let call: MistralToolCall
    }

    private var approvals: [String: Approval] = [:]

    private let connection = MistralLiveConnection()
    private let pending = PendingAsks()
    private let handle = CodexTurnHandle()
    private let sink = AgentPresentationFeed()
    private var sendsInFlight = 0
    private var wasEvicted = false
    private var trouble = PersistenceTrouble()
    private let bridge: BridgeAttachment?

    public init(
        workspacePath: String,
        session: Session,
        store: Store,
        bridge: BridgeAttachment? = nil,
        accountHome: String? = nil,
        makeClient: @escaping @Sendable (MistralClient.Configuration) -> MistralClient = MistralRunner.spawn
    ) {
        self.workspacePath = workspacePath
        self.sessionID = session.id
        self.session = session
        self.store = store
        self.bridge = bridge
        self.accountHome = accountHome
        self.makeClient = makeClient
        self.grants = SessionGrants(store: store, workspaceID: session.workspaceID)
        self.translation = MistralTranslation(context: MistralTranslation.Context(
            model: ModelIdentifier.resolve(session.model).model,
            cwd: workspacePath,
            permissionMode: session.permissionMode.cliValue
        ))
    }

    public static let spawn: @Sendable (MistralClient.Configuration) -> MistralClient = { configuration in
        MistralClient(configuration: configuration)
    }

    public nonisolated var events: AsyncStream<AgentEvent> { sink.stream() }
    public nonisolated var presentationFeed: AgentPresentationFeed? { sink }

    public var isProcessAlive: Bool { connection.current?.isProcessAlive ?? false }

    public var currentSession: Session { session }

    public var lastPersistenceFailure: String? { trouble.lastSentence }

    public var persistenceFailureCount: Int { trouble.failures }

    static let clientVersion = "1.0"

    // MARK: - SessionRunner

    public func send(_ text: String, recording: Data? = nil) async throws {
        try await send(text, recording: recording, deliveryID: nil)
    }

    public func evictIfIdle(for duration: Duration) async -> Bool {
        guard !wasEvicted, sendsInFlight == 0, !session.state.isMidTurn,
              session.agentSessionID != nil, pending.isEmpty, !sink.hasBackgroundWork else { return false }
        let lastActivity = sink.lastActivity
        guard lastActivity.duration(to: .now) >= duration,
              let waiting = try? await store.pendingDeliveries(sessionID: session.id), waiting.isEmpty else { return false }
        // Recheck after the store hop. A send or a native background event invalidates the lease.
        guard sendsInFlight == 0, !session.state.isMidTurn, pending.isEmpty,
              !sink.hasBackgroundWork, sink.lastActivity == lastActivity else { return false }
        wasEvicted = true
        terminateNow()
        return true
    }

    public func sendDelivery(_ delivery: Delivery) async throws {
        try await send(delivery.sent, recording: delivery.crewPayload, deliveryID: delivery.id)
    }

    private func send(_ text: String, recording: Data?, deliveryID: DeliveryID?) async throws {
        guard !wasEvicted else { throw ProviderIdleError.retired }
        sendsInFlight += 1
        sink.noteActivity()
        defer { sendsInFlight -= 1 }
        let generation = handle.generation
        let replacement = handle.prepareReplacement()
        defer { handle.finishReplacement(replacement) }
        try handle.check(generation)
        if handle.wasCancelled {
            for event in translation.finishInterruptedTurn() { await emit(event) }
            try handle.check(generation)
        }
        let client = try await connected()
        try handle.check(generation)
        let vibeSessionID = try await openSession(on: client)
        try handle.check(generation)

        if deliveryID == nil {
            if let recording { await persist(kind: .crew, payload: recording) } else { await persist(kind: .user, payload: Self.userPayload(text)) }
        }
        try handle.check(generation)

        if let deliveryID { try await store.beginDeliveryDispatch(id: deliveryID) }
        let promptID = try await client.beginPrompt(sessionID: vibeSessionID, text: text)
        if let deliveryID { try await store.acceptDelivery(id: deliveryID, providerTurnID: promptID.turnID) }
        guard handle.begin(turnID: promptID.turnID, generation: generation) else {
            await client.cancel(sessionID: vibeSessionID)
            throw CancellationError()
        }

        session.apply(.turnStarted)
        await save(session)
    }

    public nonisolated func cancelNow() {
        let stopped = handle.markCancelled()
        Task { await self.stopTurn(stopped) }
    }

    private func stopTurn(_ stopped: CodexTurnHandle.Stopped) async {
        if handle.generation == stopped.generation, handle.wasCancelled {
            for event in translation.finishInterruptedTurn() { await emit(event) }
            await filePendingAsks()
        }
        if handle.generation == stopped.generation, handle.wasCancelled,
           session.apply(.cancelled).moves { await save(session) }
        if handle.generation == stopped.generation, handle.wasCancelled, let vibeSessionID {
            await client?.cancel(sessionID: vibeSessionID)
        }
    }

    public nonisolated func terminateNow() {
        sink.noteProcessEnded()
        handle.markCancelled()
        connection.current?.terminateNow()
        Task { await self.shutdown() }
    }

    /// "Deny and stop the turn" is a refusal followed by a Stop. Vibe has no answer that ends the
    /// turn (no `reject_always`, no interrupt flag), and `reject_once` on its own tells the model to
    /// plan around the refusal, which it does: measured, it carried on and wrote a reply. So the
    /// refusal is sent first, which is what the user chose, and the turn is then stopped the way
    /// the Stop button stops it, ending in `session/cancel`.
    public func answer(requestID: String, decision: PermissionDecision) async {
        guard let ask = pending.take(requestID) else { return }
        await write(answerTo: ask, decision: decision, approval: approvals[requestID])
        await close(ask, as: decision.storedName, note: "")
        await grants.record(decision, from: ask)
        if case .deny(_, endsTurn: true) = decision { cancelNow() }
    }

    public func shutdown() async {
        await filePendingAsks()
        // `retired`, not `cancelled`: this is the process going away, which on an idle chat is no stop.
        if session.apply(.retired).moves { await save(session) }
        await dropConnection()
    }

    private func dropConnection() async {
        connectionGeneration += 1
        let closing = client
        let sessionToClose = vibeSessionID
        client = nil
        vibeSessionID = nil
        pumpTask?.cancel()
        pumpTask = nil
        handle.end()
        approvals.removeAll()
        for event in translation.finishInterruptedTurn() { await emit(event) }
        if let sessionToClose {
            await closing?.closeSession(sessionToClose)
        }
        await closing?.stop()
    }

    // MARK: - Connecting

    private func connected() async throws -> MistralClient {
        if let client {
            if client.isProcessAlive, await client.isClosed == false {
                return client
            }
            await dropConnection()
        }

        let stored = try? await store.setting(AgentCatalog.executablePathSettingKey(.mistral))
        let client = makeClient(MistralClient.Configuration(
            executable: AgentCatalog.executable(for: .mistral, override: stored),
            cwd: workspacePath,
            vibeHome: accountHome,
            clientName: "Bloom",
            clientVersion: Self.clientVersion
        ))
        self.client = client
        permissionConnectionID = UUID()
        connection.attach(client)
        let events = client.events
        let generation = connectionGeneration
        pumpTask = Task { [weak self] in
            for await event in events {
                await self?.handle(event, from: generation)
            }
        }
        try await client.start()
        return client
    }

    private func openSession(on client: MistralClient) async throws -> String {
        if let vibeSessionID { return vibeSessionID }

        let servers = BridgeRegistration.mistralServers(bridge)
        let opened: MistralSession
        do {
            if let stored = session.agentSessionID, !stored.isEmpty {
                do {
                    opened = try await client.resumeSession(stored, cwd: workspacePath, mcpServers: servers)
                } catch let error as MistralRPCError {
                    // A refused sign-in is the account, not the thread, and a new session would
                    // only be refused the same way and throw away the thread id on the way.
                    if MistralSessionRefusal.needsSignIn(error) { throw error }
                    opened = try await client.newSession(cwd: workspacePath, mcpServers: servers)
                } catch {
                    opened = try await client.newSession(cwd: workspacePath, mcpServers: servers)
                }
            } else {
                opened = try await client.newSession(cwd: workspacePath, mcpServers: servers)
            }
        } catch let error as MistralRPCError {
            throw MistralSessionRefusal(error)
        }

        vibeSessionID = opened.id
        translation.context.permissionMode = session.permissionMode.cliValue
        try await applySettings(on: client, to: opened)
        for event in translation.translate(.sessionReady(opened)) {
            await emit(event)
        }
        if session.agentSessionID != opened.id {
            session = session.with {
                $0.agentSessionID = opened.id
                $0.updatedAt = Date()
            }
            await save(session)
        }
        return opened.id
    }

    /// Puts the session in the chat's mode, model and thinking level, sending only what differs.
    ///
    /// The mode is sent even when Bloom's choice is Vibe's own default, because a resumed session
    /// remembers whatever it was last put in and the chat's choice is the one that stands.
    private func applySettings(on client: MistralClient, to opened: MistralSession) async throws {
        let mode = MistralMode.id(for: session.permissionMode, available: opened.modeIDs)
        if mode != opened.currentModeID {
            try await tolerating { try await client.setMode(sessionID: opened.id, modeID: mode) }
        }
        let model = wireModel
        let changesModel = !model.isEmpty && model != opened.currentModelID
        if changesModel {
            try await tolerating {
                try await client.setConfigOption(sessionID: opened.id, configID: "model", value: model)
            }
            translation.context.model = model
        }
        let effort = session.effort
        if !effort.isEmpty, changesModel || effort != opened.currentThinking {
            try await tolerating {
                try await client.setConfigOption(sessionID: opened.id, configID: "thinking", value: effort)
            }
        }
    }

    /// A rejected setting must not fail the turn: Vibe refuses a model the account cannot use and
    /// a level the model does not have, and the turn still runs on what the session has. A dead
    /// connection must fail it, because this is the last RPC before the turn is marked running,
    /// and swallowing that left `send` hanging on Grok.
    private func tolerating(_ call: () async throws -> Void) async throws {
        do {
            try await call()
        } catch let error as MistralClientError {
            switch error {
            case .connectionClosed, .notInitialized: throw error
            case .timedOut, .unexpectedResult: return
            }
        } catch {
            return
        }
    }

    // MARK: - Events

    private func handle(_ event: MistralEvent, from generation: UInt64) async {
        guard generation == connectionGeneration else { return }

        if case .closed = event, handle.wasCancelled || trouble.hasStopped { return }

        if case .permission(let request) = event {
            if handle.wasCancelled {
                await client?.answer(request.id, with: MistralPermission.cancelledResult)
                return
            }
            await ask(request)
            return
        }

        if case .update = event, handle.wasCancelled { return }

        let ending = if case .promptCompleted(let result) = event { result.requestID.turnID } else { nil as String? }
        if let ending, !handle.acceptsTerminal(turnID: ending) { return }

        for translated in translation.translate(event) {
            await emit(translated, endingTurn: ending)
        }
    }

    private func emit(_ event: AgentEvent, endingTurn: String? = nil) async {
        let intent = handle.intent
        var storedMessage: Message?
        if event.isTranscriptRow {
            storedMessage = await persist(
                kind: event.kind,
                payload: event.raw.isEmpty ? Data("{}".utf8) : event.raw,
                refID: event.refID
            )
        }

        if let endingTurn, !handle.acceptsTerminal(turnID: endingTurn, intent: intent) { return }

        switch event {
        case .result(let result):
            handle.end()
            session.apply(.turnFinished(isError: result.isError))
            session = session.with {
                $0.inputTokens += result.usage.inputTokens
                $0.outputTokens += result.usage.outputTokens
                if result.usage.contextTokens > 0 { $0.contextTokens = result.usage.contextTokens }
            }
            await save(session)

        case .error:
            handle.end()
            session.apply(.turnFinished(isError: true))
            await save(session)

        default:
            break
        }

        if let endingTurn, !handle.acceptsTerminal(turnID: endingTurn, intent: intent) { return }
        sink.yield(event, messageSeq: storedMessage?.seq)
    }

    // MARK: - Asking

    private func ask(_ request: MistralPermissionRequest) async {
        let call = translation.call(answering: request)
        let ask = MistralPermission.ask(for: request, call: call, connectionID: permissionConnectionID)
        pending.add(ask)
        approvals[ask.requestID] = Approval(request: request, call: call)

        do {
            try await store.appendPermissionAsk(sessionID: session.id, ask: ask)
        } catch {
            await report("could not store a permission question", error)
        }
        await persist(kind: .permissionAsk, payload: ask.raw, refID: ask.toolUseID)
        sink.yield(.permissionAsk(ask))

        let matched = await grants.matching(ask)
        if let matched, let claimed = pending.take(ask.requestID) {
            await write(
                answerTo: claimed, decision: .allow(scope: .session), approval: approvals[ask.requestID]
            )
            await close(claimed, as: PermissionAskOutcome.auto, note: PermissionGrantIndex.note(for: matched))
            await grants.recordUse(of: matched)
            return
        }

        guard matched == nil, pending.contains(ask.requestID) else { return }
        session.apply(.blocked)
        await save(session)
    }

    /// Stop and quit answer pending asks as ACP `cancelled`, which Vibe files as a deny with no
    /// message to the model, rather than as `reject_once`, which tells the model to plan around
    /// a refusal the user never made.
    private func filePendingAsks() async {
        for ask in pending.drain() {
            if let approval = approvals[ask.requestID] {
                await client?.answer(approval.request.id, with: MistralPermission.cancelledResult)
            }
            await close(ask, as: PermissionAskOutcome.stopped, note: "")
        }
        if session.apply(.unblocked).moves { await save(session) }
    }

    private func write(answerTo ask: PermissionAsk, decision: PermissionDecision, approval: Approval?) async {
        if let approval {
            if let optionID = MistralPermission.optionID(for: decision, in: approval.request, call: approval.call) {
                await client?.answer(approval.request.id, with: MistralPermission.selectedResult(optionID: optionID))
            } else {
                await client?.answer(approval.request.id, with: MistralPermission.cancelledResult)
            }
        }
        approvals[ask.requestID] = nil
        guard pending.isEmpty else { return }
        guard session.apply(.unblocked).moves else { return }
        await save(session)
    }

    private func close(_ ask: PermissionAsk, as decision: String, note: String) async {
        pending.remove(ask.requestID)
        approvals[ask.requestID] = nil
        do {
            try await store.resolvePermissionAsk(id: ask.requestID, decision: decision)
        } catch {
            await report("could not record a permission decision", error)
        }
        sink.yield(.permissionDecided(PermissionResolution(
            requestID: ask.requestID,
            toolUseID: ask.toolUseID,
            decision: decision,
            note: note
        )))
    }

    // MARK: - Storage

    /// The user's message, stored in Claude Code's stream-json shape so the transcript reads it
    /// back the way it reads every other backend's.
    static func userPayload(_ text: String) -> Data {
        let json = JSONValue.object([
            "type": .string("user"),
            "message": .object([
                "role": .string("user"),
                "content": .array([.object([
                    "type": .string("text"),
                    "text": .string(text),
                ])]),
            ]),
        ])
        return Data(json.compactJSON.utf8)
    }

    @discardableResult
    private func persist(kind: MessageKind, payload: Data, refID: String? = nil) async -> Message? {
        do {
            return try await store.appendNext(sessionID: session.id, kind: kind, payload: payload, refID: refID)
        } catch {
            await report("could not store a \(kind.rawValue) row", error)
            return nil
        }
    }

    private func save(_ session: Session) async {
        do {
            try await store.update(sessionID: session.id) {
                $0.agentSessionID = session.agentSessionID
                $0.state = session.state
                $0.inputTokens = session.inputTokens
                $0.outputTokens = session.outputTokens
                $0.contextTokens = session.contextTokens
                $0.updatedAt = session.updatedAt
            }
        } catch {
            await report("could not save the session", error)
        }
    }

    private func report(_ what: String, _ error: Error) async {
        Self.log.error("\(what, privacy: .public): \(error.readableMessage, privacy: .public)")

        let standing = await TranscriptStanding.of(sessionID: session.id, in: store)
        switch trouble.record(WorkspaceTrouble.recording(
            transcript: standing, complaint: TranscriptStanding.complaint(about: error)
        )) {
        case .tell(let sentence):
            sink.yield(.error(.storage(message: sentence)))
        case .stop:
            Self.log.info("the transcript for \(self.session.id.rawValue, privacy: .public) has been removed, so this run is being stopped without a word")
            terminateNow()
        case .alreadyStopped:
            break
        }
    }

    var transcriptWasRemoved: Bool { trouble.hasStopped }

    private static let log = CoreLogger(
        subsystem: Bundle.main.bundleIdentifier ?? "be.spatie.bloom",
        category: "mistral-runner"
    )
}

/// Vibe refused to open or resume a session, in words a person can act on.
///
/// The RPC's own message is Vibe's and carries no credential, so it is safe to show. It is shown
/// whole rather than parsed, except for ACP's authentication code, which gets the command.
public struct MistralSessionRefusal: Error, CustomStringConvertible, Equatable {
    public let message: String
    public let needsSignIn: Bool

    init(_ error: MistralRPCError) {
        message = error.message
        needsSignIn = Self.needsSignIn(error)
    }

    /// ACP's "authentication required". Vibe 3.2.7 answers it with "Sign in to Mistral to
    /// continue." when no account or key is configured.
    static func needsSignIn(_ error: MistralRPCError) -> Bool {
        error.code == -32000
    }

    public var description: String {
        if needsSignIn {
            return "Mistral Vibe is not signed in. Sign in from Settings > Agents, or run "
                + "`\(AgentKind.mistral.loginCommand)` in a terminal, then send again"
        }
        return message.isEmpty ? "Mistral Vibe refused to open the session" : "Mistral Vibe refused to open the session: \(message)"
    }
}

private final class MistralLiveConnection: Sendable {
    private let client = Mutex<MistralClient?>(nil)

    var current: MistralClient? { client.withLock { $0 } }

    func attach(_ client: MistralClient) {
        self.client.withLock { $0 = client }
    }
}
