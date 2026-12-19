import Foundation
import Synchronization

/// One `vibe-acp` process, spoken to in ACP JSON-RPC.
///
/// The same shape as `GrokClient`, for the same reasons: a long lived process with stdin held
/// open, `session/prompt` held open for the whole turn so its reply is an event rather than
/// something `send` waits on, and `session/request_permission` as a server to client request that
/// has to be answered. The framing is JSON-RPC's, in `MistralFrame` and `MistralOutgoing`.
///
/// Where Vibe differs, and each of these was read out of its source rather than assumed from
/// Grok's (docs/MISTRAL.md has the detail):
///
///   * **No arguments.** `vibe-acp` is ACP over stdio and nothing else. There is no leader to
///     avoid and no updater to silence.
///   * **No `initialized` notification.** ACP defines none, and Grok's habit of sending one is
///     Grok's.
///   * **Models and modes arrive on the session**, as `configOptions` and `modes`, not in
///     `initialize`.
///   * **`session/set_config_option` takes a plain string.** Grok's `{"value": …}` object is
///     refused by Vibe's request model.
public actor MistralClient {
    public struct Configuration: Sendable {
        public var executable: String
        public var cwd: String
        public var vibeHome: String?
        public var clientName: String
        public var clientVersion: String
        public var environment: [String: String]

        public init(
            executable: String = MistralClient.executable,
            cwd: String,
            vibeHome: String? = nil,
            clientName: String = "Bloom",
            clientVersion: String = "0.0.0",
            environment: [String: String] = Shell.environment()
        ) {
            self.executable = executable
            self.cwd = cwd
            self.vibeHome = vibeHome
            self.clientName = clientName
            self.clientVersion = clientVersion
            self.environment = environment
        }
    }

    public static let executable = "vibe-acp"

    public static func launch(_ configuration: Configuration) -> AgentLaunch {
        var environment = configuration.environment
        if let home = configuration.vibeHome, !home.isEmpty {
            environment = AgentAccountEnvironment.applying(kind: .mistral, home: home, to: environment)
        }
        return AgentLaunch(
            executable: configuration.executable,
            arguments: [],
            cwd: configuration.cwd,
            environment: environment
        )
    }

    private let configuration: Configuration
    private let makeProcess: @Sendable (AgentLaunch) -> any AgentProcessing
    private var process: (any AgentProcessing)?
    private let live = MistralLiveProcess()
    private var readTask: Task<Void, Never>?
    private var stderrTask: Task<Void, Never>?

    private var nextRequestID = 1
    private var pending: [MistralRequestID: CheckedContinuation<JSONValue, Error>] = [:]
    /// Prompt requests are not waited on. Their ids live here so the reply becomes an event
    /// rather than resuming a continuation that would pin `send` to the whole turn.
    private var promptIDs: Set<MistralRequestID> = []
    private var handshakeCompleted = false
    private var closedReason: String?

    private var stderrTail: [String] = []
    private static let stderrTailLimit = 40

    private let sink = EventFanout<MistralEvent>()

    public init(
        configuration: Configuration,
        makeProcess: @escaping @Sendable (AgentLaunch) -> any AgentProcessing = MistralClient.spawn
    ) {
        self.configuration = configuration
        self.makeProcess = makeProcess
    }

    public static let spawn: @Sendable (AgentLaunch) -> any AgentProcessing = { launch in
        StreamingProcess(
            executable: launch.executable,
            arguments: launch.arguments,
            cwd: launch.cwd,
            environment: launch.environment,
            mergeStderr: false
        )
    }

    public nonisolated var events: AsyncStream<MistralEvent> { sink.stream() }

    public nonisolated var isProcessAlive: Bool { live.current?.isRunning ?? false }

    public var isClosed: Bool { closedReason != nil }

    public var isReady: Bool { handshakeCompleted }

    public var diagnostics: [String] { stderrTail }

    public static let requestTimeout = Duration.seconds(120)

    // MARK: Lifecycle

    public func start() async throws {
        guard process == nil else { return }

        let process = makeProcess(Self.launch(configuration))
        self.process = process
        live.attach(process)

        let errors = process.errorLines
        let lines = process.lines
        readTask = Task { [weak self] in await self?.readLines(from: lines) }
        stderrTask = Task { [weak self] in await self?.readErrors(from: errors) }

        try await send(
            "initialize",
            params: .object([
                "protocolVersion": .integer(1),
                "clientInfo": .object([
                    "name": .string(configuration.clientName),
                    "version": .string(configuration.clientVersion),
                ]),
                // Empty on purpose, as for Grok. `fs` or `terminal` would hand Vibe's file and
                // shell work to Bloom, and `elicitation` would switch on a question tool Bloom
                // has no wire to answer.
                "clientCapabilities": .object([:]),
            ])
        )
        handshakeCompleted = true
    }

    public func stop() {
        terminateNow()
        finish(reason: "The Mistral Vibe connection was closed")
    }

    public nonisolated func terminateNow() {
        guard let process = live.claimForSignal() else { return }
        process.closeStdin()
        process.terminate()
        Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, process.isRunning else { return }
            process.kill()
        }
    }

    // MARK: Sending

    @discardableResult
    public func send(
        _ method: String, params: JSONValue?, timeout: Duration = MistralClient.requestTimeout
    ) async throws -> JSONValue {
        if let closedReason { throw MistralClientError.connectionClosed(closedReason) }
        guard process != nil else { throw MistralClientError.notInitialized }

        let id = MistralRequestID.number(nextRequestID)
        nextRequestID += 1

        let watchdog = Task { [weak self] in
            try await Task.sleep(for: timeout)
            await self?.abandon(id, method: method, after: timeout)
        }
        defer { watchdog.cancel() }

        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            write(MistralOutgoing.request(id: id, method: method, params: params))
        }
    }

    private func abandon(_ id: MistralRequestID, method: String, after timeout: Duration) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(
            throwing: MistralClientError.timedOut(method: method, seconds: Int(timeout.components.seconds))
        )
    }

    public func notify(_ method: String, params: JSONValue?) {
        write(MistralOutgoing.notification(method: method, params: params))
    }

    public func answer(_ id: MistralRequestID, with result: JSONValue) {
        write(MistralOutgoing.response(id: id, result: result))
    }

    private func write(_ line: String) {
        process?.writeLine(line)
    }

    // MARK: Typed calls

    public func newSession(cwd: String? = nil, mcpServers: [JSONValue] = []) async throws -> MistralSession {
        let result = try await send("session/new", params: .object([
            "cwd": .string(cwd ?? configuration.cwd),
            "mcpServers": .array(mcpServers),
        ]))
        guard let session = MistralSession.decode(result) else {
            throw MistralClientError.unexpectedResult(method: "session/new")
        }
        return session
    }

    public func resumeSession(
        _ sessionID: String, cwd: String? = nil, mcpServers: [JSONValue] = []
    ) async throws -> MistralSession {
        let result = try await send("session/resume", params: .object([
            "sessionId": .string(sessionID),
            "cwd": .string(cwd ?? configuration.cwd),
            "mcpServers": .array(mcpServers),
        ]))
        return MistralSession.decode(result, sessionID: sessionID) ?? MistralSession(id: sessionID)
    }

    public func setMode(sessionID: String, modeID: String) async throws {
        _ = try await send("session/set_mode", params: .object([
            "sessionId": .string(sessionID),
            "modeId": .string(modeID),
        ]))
    }

    public func setConfigOption(sessionID: String, configID: String, value: String) async throws {
        _ = try await send("session/set_config_option", params: .object([
            "sessionId": .string(sessionID),
            "configId": .string(configID),
            "value": .string(value),
        ]))
    }

    /// Starts a turn without waiting for it. The `session/prompt` reply arrives later as
    /// `.promptCompleted`, and the returned id is the turn id, because the ACP session id is
    /// stable across turns and cannot tell a cancelled prompt's reply from the next one's.
    @discardableResult
    public func beginPrompt(sessionID: String, text: String) throws -> MistralRequestID {
        if let closedReason { throw MistralClientError.connectionClosed(closedReason) }
        guard process != nil else { throw MistralClientError.notInitialized }
        let id = MistralRequestID.number(nextRequestID)
        nextRequestID += 1
        promptIDs.insert(id)
        write(MistralOutgoing.request(
            id: id,
            method: "session/prompt",
            params: .object([
                "sessionId": .string(sessionID),
                "prompt": .array([.object([
                    "type": .string("text"),
                    "text": .string(text),
                ])]),
            ])
        ))
        return id
    }

    public func cancel(sessionID: String) {
        notify("session/cancel", params: .object(["sessionId": .string(sessionID)]))
    }

    public func closeSession(_ sessionID: String) async {
        _ = try? await send("session/close", params: .object(["sessionId": .string(sessionID)]))
    }

    /// Closes the session and removes its saved history. Only for a session nobody will come back
    /// to, which today is the one model discovery opens.
    public func deleteSession(_ sessionID: String) async {
        _ = try? await send("session/delete", params: .object(["sessionId": .string(sessionID)]))
    }

    // MARK: Reading

    private func readLines(from lines: AsyncThrowingStream<String, Error>) async {
        do {
            for try await line in lines {
                guard let frame = MistralFrame.decode(line: line) else { continue }
                handle(frame)
            }
            finish(reason: "The Mistral Vibe process ended")
        } catch {
            finish(reason: error.readableMessage)
        }
    }

    private func readErrors(from errors: AsyncStream<String>) async {
        for await line in errors {
            stderrTail.append(line)
            if stderrTail.count > Self.stderrTailLimit { stderrTail.removeFirst() }
        }
    }

    private func handle(_ frame: MistralFrame) {
        switch frame {
        case .response(let id, let result, _):
            if promptIDs.remove(id) != nil {
                sink.yield(.promptCompleted(MistralPromptResult(
                    requestID: id,
                    sessionID: result["sessionId"]?.stringValue ?? "",
                    stopReason: result["stopReason"]?.stringValue ?? "end_turn",
                    raw: result
                )))
                return
            }
            pending.removeValue(forKey: id)?.resume(returning: result)

        case .failure(let id, let error, _):
            if promptIDs.remove(id) != nil {
                sink.yield(.promptCompleted(MistralPromptResult(
                    requestID: id,
                    sessionID: "",
                    stopReason: "refusal",
                    raw: .object(["message": .string(error.message)])
                )))
                return
            }
            pending.removeValue(forKey: id)?.resume(throwing: error)

        case .request(let request):
            if let permission = MistralPermissionRequest.decode(request) {
                sink.yield(.permission(permission))
            } else {
                write(MistralOutgoing.failure(
                    id: request.id,
                    code: -32601,
                    message: "Bloom does not implement \(request.method)"
                ))
            }

        case .notification(let notification):
            if notification.method == "session/update",
               let update = MistralSessionUpdate.decode(params: notification.params) {
                sink.yield(.update(update))
            } else {
                sink.yield(.unknown(method: notification.method, raw: notification.raw))
            }

        case .malformed(let raw):
            sink.yield(.unknown(method: "", raw: raw))
        }
    }

    private func finish(reason: String) {
        guard closedReason == nil else { return }
        closedReason = reason

        let waiters = pending
        pending.removeAll()
        for (_, continuation) in waiters {
            continuation.resume(throwing: MistralClientError.connectionClosed(reason))
        }
        promptIDs.removeAll()

        sink.yield(.closed(reason: reason))
        sink.finish()
        process = nil
        readTask = nil
        stderrTask = nil
    }
}

private final class MistralLiveProcess: Sendable {
    private struct State {
        var process: (any AgentProcessing)?
        var signalled = false
    }

    private let state = Mutex(State())

    var current: (any AgentProcessing)? { state.withLock(\.process) }

    func attach(_ process: any AgentProcessing) {
        state.withLock { state in
            state.process = process
            state.signalled = false
        }
    }

    func claimForSignal() -> (any AgentProcessing)? {
        state.withLock { state -> (any AgentProcessing)? in
            guard !state.signalled, let process = state.process else { return nil }
            state.signalled = true
            return process
        }
    }
}
