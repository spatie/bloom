import Foundation
import Synchronization

/// Bloom's end of the bridge: one listening socket for the whole app, one connection per running
/// agent process, and one identity per connection.
///
/// **It never constructs an `AgentRunner`, and nothing added to it ever may.** One runner per
/// session is held today in main-actor UI object identity: `AppModel.workspaceModels`,
/// `WorkspaceModel.transcript(for:)` and `TranscriptModel.ensureRunner`, whose sibling
/// `makeRunner` is documented as the one place a backend becomes a process. A handler that built
/// its own runner would put a second CLI process on the same session row and the same worktree,
/// both writing `agent_session_id` and both editing the same files. Every operation that needs a
/// runner (starting a child's first turn, delivering a message or a report) hops to the main actor
/// and goes through the doors the UI uses. `whoami` needs no runner, so phase one only has to
/// establish the rule.
///
/// It also holds no database connection of its own. `Store` is an actor whose `update` methods
/// re-read inside the actor, so a handler on a background task may call them directly; what it
/// must never do is open a second `SQLiteDatabase` on the file, because the cross-connection
/// sequence race is what `UNIQUE(session_id, seq)` and the retry in `appendNext` exist to survive
/// rather than to invite.
public final class BridgeServer: Sendable {
    public struct Access: Sendable {
        let socketPermissions: Int
        let configDirectoryPermissions: Int
        let configFilePermissions: Int

        public static let ownerOnly = Access(
            socketPermissions: 0o700,
            configDirectoryPermissions: 0o700,
            configFilePermissions: 0o600
        )
        public static let sharedGroup = Access(
            socketPermissions: 0o660,
            // Keep setgid on the directory so atomic config writes inherit `bloom-work` rather
            // than the Runner's primary group. A 0640 file in that other group is invisible to
            // the sandbox user even though the directory itself is traversable.
            configDirectoryPermissions: 0o2750,
            configFilePermissions: 0o640
        )
    }

    private let store: Store
    private let toolbox: BridgeToolbox
    public let registry: BridgeRegistry
    public let socketPath: String
    /// Said out loud where the app can log it. The core has no logger of its own and should not
    /// grow one for this.
    private let note: @Sendable (String) -> Void
    let access: Access

    private let listener = Mutex<UnixSocketListener?>(nil)

    /// The owner's standalone token, on disk beside the database. See `BridgeOwnerToken` for why
    /// this one persists when no session token does.
    public let ownerToken: BridgeOwnerToken

    public init(
        store: Store,
        socketPath: String,
        registry: BridgeRegistry = BridgeRegistry(),
        toolbox: BridgeToolbox = .standard,
        access: Access = .ownerOnly,
        note: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.store = store
        self.socketPath = socketPath
        self.registry = registry
        self.toolbox = toolbox
        self.access = access
        self.note = note
        self.ownerToken = BridgeOwnerToken.beside(databasePath: store.path)
    }

    /// The socket for the instance holding this store's database.
    public convenience init(
        store: Store,
        registry: BridgeRegistry = BridgeRegistry(),
        toolbox: BridgeToolbox = .standard,
        access: Access = .ownerOnly,
        note: @escaping @Sendable (String) -> Void = { _ in }
    ) throws {
        self.init(
            store: store,
            socketPath: try BridgeSocketPath.derive(databasePath: store.path),
            registry: registry,
            toolbox: toolbox,
            access: access,
            note: note
        )
    }

    /// `[weak self]` rather than `[self]`, and it is the difference between a server that can be
    /// let go of and one that can only be told to `stop()`.
    ///
    /// The accept handler is held by the `DispatchSource`, the source by the listener and the
    /// listener by this server, so a strong capture here closed the ring and nothing in it was
    /// ever released. A server dropped out of scope went on listening, and its socket file stayed
    /// on disk because the listener's `deinit`, which is what removes it, could not run. On a real
    /// installation only one server is ever built and the socket name is derived from the database
    /// path, so a successor unlinks it before binding and nobody notices; in a test suite that
    /// builds one per case it left 44 sockets and 19 config directories behind.
    ///
    /// A connection already being served does hold the server, through the `Task` below, for as
    /// long as that agent is talking. That is not the cycle: it ends when the conversation does.
    public func start() throws {
        try listener.withLock { held in
            guard held == nil else { return }
            held = try UnixSocketListener(path: socketPath, permissions: access.socketPermissions) { [weak self] connection in
                guard let self else {
                    // The server this socket belonged to is gone, so nothing will ever answer.
                    // Closing beats leaving the caller waiting on a hello that is not coming.
                    connection.close()
                    return
                }
                Task { await self.serve(connection) }
            }
        }
        sweepConfigDirectory()
        admitOwner()
        note("bridge listening on \(socketPath)")
    }

    // MARK: The owner's own client

    /// Reads the standalone token off disk, minting one the first time, and lets it through the
    /// handshake.
    ///
    /// Done at start rather than when the Settings pane is opened, because the configuration the
    /// owner pasted months ago has to work on this launch without anybody visiting a settings
    /// window first. A failure is survivable and is not an alert: everything else on this socket
    /// still works, and the only thing lost is a door nobody may be using.
    private func admitOwner() {
        do {
            registry.admit(ownerToken: try ownerToken.load())
        } catch {
            note("could not read the standalone bridge token: \(error.readableMessage)")
        }
    }

    /// What the owner pastes into their own MCP configuration, or nil when this build has no shim
    /// to point at, which is a bundle assembled without one and every test that did not ask for a
    /// bridge.
    ///
    /// The role in it is `owner`, and like every other role in an attachment it is carried for
    /// diagnostics only: the server resolves the real one from the token. See
    /// `BridgeProtocol.roleVariable`.
    public func ownerAttachment() -> BridgeAttachment? {
        guard let shimPath = BridgeRegistration.shimPath() else { return nil }
        guard let token = try? ownerToken.load() else { return nil }
        registry.admit(ownerToken: token)
        return BridgeAttachment(
            shimPath: shimPath,
            socketPath: socketPath,
            token: token,
            role: .owner
        )
    }

    /// Revokes the standalone token and issues its replacement.
    ///
    /// The old one stops being answered the moment this returns, so whatever the owner pasted
    /// somewhere goes dead. That is the point of the button, and the pane offering it says so.
    @discardableResult
    public func regenerateOwnerToken() throws -> String {
        let token = try ownerToken.regenerate()
        registry.admit(ownerToken: token)
        note("the standalone bridge token was regenerated")
        return token
    }

    public func stop() {
        listener.withLock { held in
            held?.stop()
            held = nil
        }
    }

    /// What a session's shim is told, minted fresh. Called once per runner, which is once per
    /// session per launch of the app, by whoever is about to build that process's argv.
    ///
    /// The role is `.workspace` whoever started the workspace. What an agent-started workspace may
    /// not do is decided by the tools that care, off its row. See `BridgeRole`.
    public func attach(
        session: Session,
        workspace: Workspace,
        shimPath: String,
        configurationPath: String? = nil
    ) -> BridgeAttachment {
        let role = BridgeRole.workspace
        let token = registry.mint(sessionID: session.id, workspaceID: workspace.id, role: role)
        return BridgeAttachment(
            shimPath: shimPath,
            socketPath: socketPath,
            token: token,
            role: role,
            configurationPath: configurationPath
        )
    }

    /// The same, plus whatever this chat's backend needs written to disk first.
    ///
    /// Nil when there is no shim to point at, which is a build assembled without one and every
    /// test that did not ask for a bridge. The chat then runs with no bridge tools, which is what
    /// every chat had before this existed, rather than failing to start.
    public func register(
        session: Session, workspace: Workspace, reusing handle: BridgeHandle? = nil,
        reconnectable: Bool = false
    ) -> BridgeHandle? {
        guard let shimPath = BridgeRegistration.shimPath() else {
            note("no bloom-bridge beside the running executable, so \(session.id) gets no bridge")
            return nil
        }
        let configurationPath = reconnectable ? configPath(for: session.id) : nil
        // Preparing a resume command must not revoke the running CLI's token.
        if let handle,
           handle.attachment.socketPath == socketPath,
           handle.attachment.shimPath == shimPath,
           handle.attachment.configurationPath == configurationPath,
           registry.identity(forToken: handle.attachment.token) == BridgeIdentity(
               sessionID: session.id, workspaceID: workspace.id, role: .workspace
           ) {
            return handle
        }
        let attachment = attach(
            session: session, workspace: workspace, shimPath: shimPath, configurationPath: configurationPath
        )
        if !reconnectable, session.agentKind == .codex || session.agentKind == .grok {
            return BridgeHandle(attachment: attachment, mcpConfigPath: nil)
        }
        do {
            let path = try BridgeRegistration.writeClaudeConfig(
                attachment,
                sessionID: session.id,
                directory: configDirectory,
                directoryPermissions: access.configDirectoryPermissions,
                filePermissions: access.configFilePermissions
            )
            sweepConfigDirectory()
            return BridgeHandle(attachment: attachment, mcpConfigPath: path)
        } catch {
            note("could not write the bridge config for \(session.id): \(error.readableMessage)")
            return nil
        }
    }

    /// The same, for the conversation that belongs to Bloom rather than to a workspace.
    ///
    /// **It comes in on the owner's own token rather than one minted for it, and that is the whole
    /// design rather than a shortcut.** `BridgeIdentity.owner` is defined as the owner sitting in
    /// no workspace, with no session and no worktree behind it, which is exactly what this chat is;
    /// minting a session token for it would have meant inventing a fourth role, or a workspace for
    /// it to be scoped to. On the owner's token it gets the eleven owner tools that already exist,
    /// gated by the same `roles` sets the owner's terminal is gated by, with no second rule to
    /// keep in step.
    ///
    /// The session is recorded in the registry all the same, and that is not bookkeeping: the
    /// config sweep deletes the file for any session it does not recognise, and a chat with no
    /// minted token is a chat the sweep would have disconnected the moment another one started.
    ///
    /// Nil when there is no shim to point at, exactly as `register` is: the chat then runs with no
    /// bridge tools, which is a conversation that can talk and cannot look anything up, rather
    /// than a conversation that fails to start.
    public func register(askSession session: Session) -> BridgeHandle? {
        guard let attachment = ownerAttachment() else {
            note("no bloom-bridge beside the running executable, so \(session.id) gets no bridge")
            return nil
        }
        registry.attachOwner(sessionID: session.id)
        do {
            let path = try BridgeRegistration.writeClaudeConfig(
                attachment,
                sessionID: session.id,
                directory: configDirectory,
                directoryPermissions: access.configDirectoryPermissions,
                filePermissions: access.configFilePermissions
            )
            sweepConfigDirectory()
            return BridgeHandle(attachment: attachment, mcpConfigPath: path)
        } catch {
            note("could not write the bridge config for \(session.id): \(error.readableMessage)")
            return nil
        }
    }

    /// Drops a session's token and the config file that carried it.
    ///
    /// The token is refused at the handshake from this moment, so the file is a dead letter: it
    /// names a shim binary and a socket that will answer it with "Bloom does not recognise this
    /// token". Leaving it behind is what filled the config directory with 63 of them.
    public func retire(sessionID: SessionID) {
        registry.retire(sessionID: sessionID)
        try? FileManager.default.removeItem(atPath: configPath(for: sessionID))
    }

    /// Removes every config file whose token nothing could still use.
    ///
    /// Nothing removed these, and unlike the socket beside them they are one per session rather
    /// than one per instance, so they only ever grew. Tokens live in memory for one launch, which
    /// makes the test cheap and exact: a file whose session is not currently minted is a file no
    /// handshake can ever accept again, whether its session was retired a minute ago or its whole
    /// launch ended last week. Run when the server starts, which clears out everything a previous
    /// launch left, and after each registration, so a long-running app does not accumulate the
    /// sessions it has finished with.
    ///
    /// Failures are ignored on purpose. A chat must not fail to start because a scratch file in a
    /// temporary directory could not be deleted.
    public func sweepConfigDirectory() {
        let live = registry.liveSessions
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: configDirectory) else { return }
        for name in names where name.hasSuffix(Self.configSuffix) {
            let session = SessionID(rawValue: String(name.dropLast(Self.configSuffix.count)))
            guard !live.contains(session) else { continue }
            try? manager.removeItem(atPath: (configDirectory as NSString).appendingPathComponent(name))
        }
    }

    static let configSuffix = ".mcp.json"

    public func configPath(for sessionID: SessionID) -> String {
        (configDirectory as NSString).appendingPathComponent("\(sessionID)\(Self.configSuffix)")
    }

    /// Where the per-session Claude Code config files live: one directory per instance, named from
    /// the same fingerprint as the socket beside it, so Bloom and Bloom Dev cannot read each
    /// other's. Owner-only by default; a machine grants its sandbox group read access.
    public var configDirectory: String {
        (socketPath as NSString).deletingPathExtension + ".d"
    }

    // MARK: One connection

    private func serve(_ connection: UnixSocketConnection) async {
        var iterator = connection.lines.makeAsyncIterator()

        // The hello, first line and nothing before it. A connection that sends MCP straight away
        // is a connection that did not come from a shim of this version, and it is refused rather
        // than guessed at.
        guard let opening = await iterator.next() else {
            connection.close()
            return
        }
        guard let hello = await handshake(opening, on: connection) else {
            connection.close()
            return
        }

        while let line = await iterator.next() {
            // A handshake does not grant authority for the lifetime of a socket. Rotation and
            // retirement must also revoke clients that were already connected.
            guard let identity = registry.identity(forToken: hello.token) else { break }
            let dispatch = BridgeDispatch(store: store, identity: identity, toolbox: toolbox)
            let request = MCPRequest.decode(line)?.replyID
            let reply = await BridgeCall.$isWanted.withValue({ connection.isWaiting(for: request) }) {
                await dispatch.respond(to: line)
            }
            if let reply { connection.writeLine(reply) }
        }
        connection.close()
    }

    /// Answers the hello and says who is calling, or refuses in one sentence.
    ///
    /// The version is judged before the token, so a shim from a newer bundle meeting an older
    /// running Bloom is told about the version rather than about an unknown token, which is what
    /// it would otherwise look like: the token really would be unknown, because it was minted by
    /// the other copy.
    private func handshake(_ line: String, on connection: UnixSocketConnection) async -> BridgeHello? {
        guard let data = line.data(using: .utf8),
              let hello = try? JSONDecoder().decode(BridgeHello.self, from: data)
        else {
            refuse("This is Bloom's workspace bridge and that was not a hello frame.", on: connection)
            return nil
        }
        if let problem = BridgeProtocol.problem(with: hello) {
            refuse(problem, on: connection)
            note("bridge refused a shim speaking protocol \(hello.version)")
            return nil
        }
        guard let identity = registry.identity(forToken: hello.token) else {
            // What a stale token means depends entirely on which kind it is, and only the claimed
            // role says which. `BridgeProtocol.unrecognisedToken(claiming:)` holds both answers
            // and the reasoning behind the split.
            refuse(BridgeProtocol.unrecognisedToken(claiming: hello.role), on: connection)
            note("bridge refused an unknown token claiming role \(hello.role)")
            return nil
        }
        if hello.role != identity.role.rawValue {
            // Logged and ignored. The environment is the shim's claim and anything running as the
            // user can make it; the database is the answer.
            note("bridge caller claimed role \(hello.role) and is \(identity.role.rawValue)")
        }
        if identity.role == .owner, let problem = await ownerPlacementProblem(on: connection) {
            refuse(problem, on: connection)
            note("bridge refused the owner's token from a shim running inside a workspace")
            return nil
        }
        connection.writeLine(encode(BridgeWelcome.accepting()))
        return hello
    }

    /// Why the owner's token is not welcome from where this shim is running, or nil. See
    /// `BridgeOwnerPlacement`, which holds the decision and the measurement behind it; this only
    /// fetches the two facts it needs. A store that cannot answer lets the connection through, for
    /// the reason that type gives about a directory that cannot be read.
    private func ownerPlacementProblem(on connection: UnixSocketConnection) async -> String? {
        guard let pid = connection.peerProcessID,
              let directory = ProcessWorkingDirectory.of(pid),
              let workspaces = try? await store.workspaces()
        else { return nil }
        var descends: Bool?
        if BridgeOwnerPlacement.needsLineage(workingDirectory: directory, workspaces: workspaces) {
            descends = await ProcessTable.current()?.descends(
                pid,
                fromApp: ProcessInfo.processInfo.processIdentifier,
                tmuxSocket: TmuxSessions.socketName(databasePath: store.path)
            )
        }
        return BridgeOwnerPlacement.refusal(
            workingDirectory: directory, workspaces: workspaces, descendsFromBloom: descends
        )
    }

    private func refuse(_ problem: String, on connection: UnixSocketConnection) {
        connection.writeLine(encode(BridgeWelcome.refusing(problem)))
    }

    private func encode(_ welcome: BridgeWelcome) -> String {
        guard let data = try? JSONEncoder().encode(welcome) else {
            // Unreachable for three fields of plain types. Answered with something the shim can
            // still parse rather than with silence, because silence is the one outcome the
            // handshake exists to prevent.
            return #"{"version":\#(BridgeProtocol.version),"accepted":false}"#
        }
        return String(decoding: data, as: UTF8.self)
    }
}
