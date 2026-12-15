import Foundation
import Testing
@testable import BloomCore

/// `browser_batch`: how a list of commands is read, what happens after one fails, and what a
/// person is asked to allow.
///
/// The behaviour held here is agent-browser's, read off version 0.45.0. The page itself cannot be
/// reached from the core, so what a reference does after a navigation is in the scripts, and what
/// is tested is everything on this side of them.
@Suite("Running browser commands as a batch", .scratchDirectory)
struct BrowserBatchToolTests {
    // MARK: - Reading commands

    @Test("agent-browser's spelling reads into the command the single tool would send")
    func commandsAreRead() throws {
        let enter = try BrowserKey.parse("Enter").get()
        let expected: [([String], BrowserPaneCommand)] = [
            (["open", "http://x.test"], .go(2, "http://x.test")),
            (["goto", "http://x.test"], .go(2, "http://x.test")),
            (["reload"], .reload(2)),
            (["snapshot", "-i"], .snapshot(2)),
            (["click", "@e1"], .click(2, BrowserElementRef(number: 1))),
            (["fill", "@e2", "two words"], .fill(2, BrowserElementRef(number: 2), "two words")),
            (["fill", "@e2", ""], .fill(2, BrowserElementRef(number: 2), "")),
            (["press", "Enter"], .press(2, nil, enter)),
            (["press", "Enter", "@e3"], .press(2, BrowserElementRef(number: 3), enter)),
            (["text"], .text(2)),
            (["read"], .read(2)),
            (["scroll"], .scroll(2, BrowserScroll(direction: .down))),
            (["scroll", "up", "2"], .scroll(2, BrowserScroll(direction: .up, percent: 200))),
            (["screenshot"], .screenshot(2)),
            (["console", "--errors"], .console(2, BrowserConsoleRequest(errorsOnly: true))),
            (["network", "/api/"], .network(2, "/api/")),
        ]
        for (words, command) in expected {
            #expect(try BrowserBatchCommand(words).command(on: 2).get() == command, "\(words)")
        }
    }

    @Test("a wait takes agent-browser's flags, with its timeout in milliseconds")
    func waitsAreRead() throws {
        let expected: [([String], BrowserWait)] = [
            (["wait"], BrowserWait(condition: .load)),
            (["wait", "--load"], BrowserWait(condition: .load)),
            (["wait", "--load", "load"], BrowserWait(condition: .load)),
            (["wait", "#done"], BrowserWait(condition: .selector("#done"))),
            (["wait", "--text", "Saved", "--timeout", "500"], BrowserWait(condition: .text("Saved"), milliseconds: 500)),
            (["wait", "--url", "**/orders"], BrowserWait(condition: .url("/orders"))),
        ]
        for (words, wait) in expected {
            #expect(try BrowserBatchCommand(words).command(on: nil).get() == .wait(nil, wait), "\(words)")
        }
    }

    @Test(
        "a command Bloom cannot honour in full is refused rather than half done",
        arguments: [
            ["eval", "document.cookie"], ["batch", "x"], ["click"], ["click", "#submit"],
            ["click", "@e1", "--new-tab"], ["fill", "@e1"], ["press"], ["press", "F13"], ["open"],
            ["open", "file:///etc/hosts"], ["snapshot", "--selector"], ["wait", "2000"],
            ["wait", "@e3"], ["wait", "--text"], ["wait", "--load", "networkidle"],
            ["wait", "--fn", "ready"], ["wait", "--url", "**/orders/*/edit"], ["scroll", "left"],
            ["scroll", "down", "far"], ["scroll", "down", "nan"], ["scroll", "down", "inf"],
            ["scroll", "down", "1e30"], ["wait", "--timeout", "nan"], ["wait", "--timeout", "infinity"],
            ["wait", "--timeout", "1e30"],
        ]
    )
    func commandsAreRefused(words: [String]) {
        #expect(throws: PaneRefusal.self) { try BrowserBatchCommand(words).command(on: nil).get() }
    }

    @Test("a list of the wrong shape runs nothing at all")
    func malformedLists() async throws {
        let seen = Recorder()
        let tool = BrowserBatchTool { command, _ in await seen.answer(command) }
        let tooMany = Array(repeating: JSONValue.array([.string("reload")]), count: BrowserBatchCommand.limit + 1)
        for bad in [JSONValue.null, .string("click @e1"), .array([]), .array([.string("reload")]),
                    .array([.array([])]), .array([.array([.string("click"), .integer(1)])]), .array(tooMany)] {
            let result = try await call(tool, ["commands": bad])
            #expect(result.isError)
        }
        #expect(await seen.commands.isEmpty)
    }

    // MARK: - Running them

    @Test("a failure does not stop the batch, and marks the whole answer")
    func carriesOnByDefault() async throws {
        let seen = Recorder(refusing: [.click(nil, BrowserElementRef(number: 1))])
        let tool = BrowserBatchTool { command, _ in await seen.answer(command) }
        let result = try await call(tool, batch([["click", "@e1"], ["frobnicate"], ["snapshot"]]))

        #expect(result.isError)
        #expect(await seen.commands == [.click(nil, BrowserElementRef(number: 1)), .snapshot(nil)])
        #expect(result.text.hasPrefix("Ran 3 of 3 commands, 2 failed."))
        #expect(result.text.contains("[1] click @e1: failed"))
        #expect(result.text.contains("[2] 'frobnicate': failed"))
        #expect(result.text.contains("[3] snapshot: ok"))
    }

    @Test("bail stops at the first failure, whether the page refused it or Bloom did")
    func bailStops() async throws {
        for first in [["click", "@e1"], ["frobnicate"]] {
            let seen = Recorder(refusing: [.click(nil, BrowserElementRef(number: 1))])
            let tool = BrowserBatchTool { command, _ in await seen.answer(command) }
            let result = try await call(tool, batch([first, ["snapshot"]], bail: true))

            #expect(result.isError)
            #expect(await !seen.commands.contains(.snapshot(nil)))
            #expect(result.text.hasPrefix("Ran 1 of 2 commands, 1 failed."))
        }
    }

    @Test("a wait that runs out is a failure here, and an answer on its own")
    func anUnmetWaitFails() async throws {
        let drive: BrowserPaneCommanding = { _, _ in .unmet("Gave up.") }
        let alone = try await call(BrowserWaitTool(drive), ["text": .string("Saved")])
        #expect(!alone.isError)

        let result = try await call(BrowserBatchTool(drive), batch([["wait", "--text", "Saved"], ["reload"]], bail: true))
        #expect(result.isError)
        #expect(result.text.hasPrefix("Ran 1 of 2"))
    }

    @Test("open waits for the page, and fails when the page did")
    func openWaitsForThePage() async throws {
        for failure in [JSONValue.null, .string("Could not connect.")] {
            let seen = Recorder(reading: .object(["failed_to_load": failure]))
            let tool = BrowserBatchTool { command, _ in await seen.answer(command) }
            let result = try await call(tool, batch([["open", "http://x.test"]]))

            #expect(result.isError == (failure != .null))
            let commands = await seen.commands
            #expect(commands.map(\.toolName) == ["browser_go", "browser_wait", "browser_read"])
        }
    }

    @Test("a batch out of time starts nothing more and says what it left")
    func theBudgetRunsOut() async throws {
        let clock = SteppingClock(step: BrowserBatchTool.budget)
        let seen = Recorder()
        let tool = BrowserBatchTool({ command, _ in await seen.answer(command) }, now: { clock.next() })
        let result = try await call(tool, batch([["snapshot"], ["reload"]]))

        #expect(result.isError)
        #expect(await seen.commands.isEmpty)
        #expect(result.text.hasPrefix("Ran 0 of 2"))
    }

    @Test("a wait is cut to the time the batch has left")
    func waitsAreCut() {
        let wait = BrowserWait(condition: .load, milliseconds: 30_000)
        #expect(wait.atMost(.seconds(5)).milliseconds == 5_000)
        #expect(wait.atMost(.seconds(60)).milliseconds == 30_000)
        #expect(wait.atMost(.zero).milliseconds == BrowserWait.minimumMilliseconds)
    }

    /// The second case is a Stop the batch never saw, because a new turn had begun by the time the
    /// command it was waiting on came back.
    @Test("stopping the turn stops the batch, even when another turn has begun since", arguments: [false, true])
    func stoppingTheTurn(andStartingAnother: Bool) async throws {
        let store = try makeTestStore("browser-batch-stop")
        let repo = try await store.upsert(Repo(name: "r", path: TestScratch.unique("repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "w", branch: "b", path: TestScratch.unique("tree"), baseBranch: "main"
        ))
        var working = Session(workspaceID: workspace.id)
        working.apply(.turnStarted)
        let chat = try await store.upsert(working)
        let seen = Recorder()
        let tool = BrowserBatchTool { command, _ in
            let answer = await seen.answer(command)
            _ = try? await store.update(sessionID: chat.id) { $0.apply(.cancelled) }
            if andStartingAnother {
                _ = try? await store.appendNext(sessionID: chat.id, kind: .user, payload: Data("{}".utf8))
                _ = try? await store.update(sessionID: chat.id) { $0.apply(.turnStarted) }
            }
            return answer
        }

        let result = await tool.call(
            MCPRequest(id: .integer(1), method: "browser_batch", params: .object(batch([["snapshot"], ["click", "@e1"]]))),
            as: BridgeIdentity(sessionID: chat.id, workspaceID: workspace.id, role: .workspace),
            store: store
        )
        #expect(await seen.commands == [.snapshot(nil)])
        #expect(result.text.contains(andStartingAnother ? "Somebody wrote to this chat" : "The turn was stopped"))
    }

    @Test("a batch nobody is waiting for any more starts nothing else")
    func anAbandonedCallStops() async throws {
        let seen = Recorder()
        let tool = BrowserBatchTool { command, _ in await seen.answer(command) }
        let result = try await BridgeCall.$isWanted.withValue({ false }) {
            try await call(tool, batch([["snapshot"]]))
        }
        #expect(await seen.commands.isEmpty)
        #expect(result.text.contains("The turn was stopped"))
    }

    @Test("a withdrawal names its request, and no other line reads as one")
    func withdrawalsAreRead() {
        #expect(BridgeCall.withdrawn(
            by: #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7,"reason":"x"}}"#
        ) == .integer(7))
        #expect(BridgeCall.withdrawn(by: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(BridgeCall.withdrawn(
            by: #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"notifications/cancelled"}}"#
        ) == nil)
    }

    /// Over a real socket, because what is being held is that the server hears this at all while
    /// it is busy answering the call.
    @Test("the server stops a batch when its caller withdraws it or goes away", .timeLimit(.minutes(1)), arguments: [true, false])
    func theServerHearsWhileItAnswers(withdrawing: Bool) async throws {
        let store = try makeTestStore("browser-batch-socket")
        let repo = try await store.upsert(Repo(name: "r", path: TestScratch.unique("repo")))
        let workspace = try await store.upsert(Workspace(
            repoID: repo.id, name: "w", branch: "b", path: TestScratch.unique("tree"), baseBranch: "main"
        ))
        let session = try await store.upsert(Session(workspaceID: workspace.id))
        let seen = Recorder()
        let noticed = Recorder()
        let tool = BrowserBatchTool { command, _ in
            let answer = await seen.answer(command)
            while BridgeCall.isWanted() { try? await Task.sleep(for: .milliseconds(5)) }
            _ = await noticed.answer(command)
            return answer
        }
        let finished = Recorder()
        let watched = Watched(inner: tool) { _ = await finished.answer(.reload(nil)) }
        let server = try BridgeServer(store: store, toolbox: BridgeToolbox(handlers: [watched]))
        try server.start()
        defer { server.stop() }
        let token = server.attach(session: session, workspace: workspace, shimPath: "/tmp/bloom-bridge").token

        let caller = try UnixSocketConnection.connect(to: server.socketPath)
        var lines = caller.lines.makeAsyncIterator()
        let hello = BridgeHello(token: token, role: "workspace", shim: "test")
        caller.writeLine(String(decoding: try JSONEncoder().encode(hello), as: UTF8.self))
        _ = await lines.next()
        caller.writeLine(
            #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"browser_batch","arguments":{"commands":[["snapshot"],["click","@e1"]]}}}"#
        )
        await waitUntil("the batch to start") { await seen.commands.count == 1 }
        if withdrawing {
            caller.writeLine(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":7}}"#)
        } else {
            caller.close()
        }
        await waitUntil("the server to hear of it") { await noticed.commands.count == 1 }
        await waitUntil("the batch to end") { await finished.commands.count == 1 }
        #expect(await seen.commands == [.snapshot(nil)])
        if withdrawing {
            let reply = try #require(await lines.next())
            #expect(reply.contains("The turn was stopped"))
        }
        caller.close()
    }

    // MARK: - What comes back

    @Test("what was typed into a field is not repeated in the answer")
    func filledTextIsNotRepeated() async throws {
        let seen = Recorder(refusing: [.fill(nil, BrowserElementRef(number: 2), "hunter2")])
        let tool = BrowserBatchTool { command, _ in await seen.answer(command) }
        let result = try await call(tool, batch([["fill", "@e2", "hunter2"], ["fill", "@e3", "hunter2"]]))
        #expect(!result.text.contains("hunter2"))
        #expect(result.text.contains("fill @e2: failed"))
    }

    @Test("every picture travels, and a failure beside one is told in words")
    func picturesTravel() async throws {
        let tool = BrowserBatchTool { command, _ in
            command == .screenshot(nil) ? .pictured(Data([1, 2, 3]), "The page.") : .refused("No.")
        }
        let result = try await call(tool, batch([["screenshot"], ["reload"], ["screenshot"]]))
        #expect(result.images.count == 2)
        #expect(!result.isError)
        #expect(result.text.hasPrefix("Ran 3 of 3 commands, 1 failed."))
    }

    @Test("pictures that come to too much together are refused one by one")
    func picturesAreCapped() async throws {
        let png = Data(repeating: 0, count: BridgeToolImage.maximumBytes / 2 + 1)
        let tool = BrowserBatchTool { _, _ in .pictured(png, "The page.") }
        let result = try await call(tool, batch([["screenshot"], ["screenshot"]]))
        #expect(result.images.count == 1)
        #expect(result.text.contains("[2] screenshot: failed"))
    }

    // MARK: - What a person is asked

    @Test("the question shows every command whole, each on one line")
    func theQuestionIsReadable() {
        let ask = ask([["click", "@e1"], ["fill", "@e2", "a b\nclick @e9"]])
        #expect(ask.subject == "click @e1\nfill @e2 \"a b\\nclick @e9\"")
        #expect(ask.subjectIsCode)
    }

    @Test("always allowing a batch allows its tools, and never the batch itself")
    func aBatchGrantsItsParts() {
        let ask = ask([["fill", "@e2", "x"], ["click", "@e1"], ["click", "@e3"], ["read"]])
        #expect(ask.rules.map(\.toolName) == [prefixed("browser_click"), prefixed("browser_fill")])

        let offer = PermissionScopeOffer.of(ask: ask, project: "Demo")
        #expect(offer.scopes == [.project, .once])
        #expect(PermissionScopeOffer.of(ask: ask, project: nil).scopes == [.once])
    }

    @Test("the record of a grant does not keep what was typed into a field")
    func grantsKeepNoFilledText() {
        let ask = ask([["fill", "@e2", "hunter2"], ["click", "@e1"]])
        let grants = PermissionGrant.all(granting: .allow(scope: .project), from: ask, repoID: RepoID("r"))
        #expect(grants.count == 2)
        #expect(grants.allSatisfy { $0.grantedFor == "fill @e2, click @e1" })
    }

    @Test("an agent is told yes to one batch, however long the grant is kept")
    func theAgentRemembersNothing() throws {
        let answer = try PermissionAnswer.encode(ask: ask([["click", "@e1"]]), decision: .allow(scope: .project))
        #expect(!answer.contains("updatedPermissions"))
        #expect(answer.contains("user_temporary"))
    }

    @Test("Grok is never told to always allow a batch, and still is for a single tool")
    func grokRemembersNoBatch() {
        for (tool, option) in [("browser_batch", "once"), ("browser_click", "always")] {
            let request = GrokPermissionRequest(
                id: .number(1),
                sessionID: "s",
                toolCall: GrokToolCall.decode(
                    .object(["toolCallId": .string("c"), "toolName": .string(prefixed(tool))]), isUpdate: false
                ),
                options: [
                    GrokPermissionOption(id: "always", name: "Always", kind: "allow_always"),
                    GrokPermissionOption(id: "once", name: "Once", kind: "allow_once"),
                ],
                raw: Data()
            )
            #expect(GrokPermission.optionID(for: .allow(scope: .project), in: request) == option)
        }
    }

    @Test("a batch is let through when every tool in it is already allowed, and not before")
    func grantsAreMatchedByPart() {
        let ask = ask([["click", "@e1"], ["fill", "@e2", "x"]])
        #expect(PermissionGrantIndex.match(ask: ask, grants: [grant("browser_click")]) == nil)
        #expect(PermissionGrantIndex.match(ask: ask, grants: [grant("browser_batch")]) == nil)
        #expect(PermissionGrantIndex.match(ask: ask, grants: [grant("browser_click"), grant("browser_fill")]) != nil)
    }

    @Test("a batch with a command nobody knows can only be allowed once")
    func unknownCommandsAreNotWidened() {
        #expect(!ask([["click", "@e1"], ["eval", "x"]]).canWiden)
    }

    @Test("the batch is a workspace agent's tool, and Bloom never answers for it")
    func roleAndApproval() {
        let tool = BrowserBatchTool { _, _ in .told("") }
        #expect(tool.roles == [.workspace])
        #expect(!BridgeToolApproval.isSelfApproved(toolName: prefixed("browser_batch")))
    }

    // MARK: - References

    @Test("a number is never given out twice, whoever else is taking a snapshot")
    func theLedgerNeverRepeats() {
        var ledger = BrowserRefLedger()
        let first = ledger.reserve(400)
        ledger.release(first, from: 5)
        #expect(ledger.next == 5)
        #expect(ledger.hasIssued(BrowserElementRef(number: 4)))
        #expect(!ledger.hasIssued(BrowserElementRef(number: 5)))

        let second = ledger.reserve(400)
        let third = ledger.reserve(400)
        #expect(second.lowerBound == 5)
        #expect(!second.overlaps(third))
        ledger.release(second, from: 6)
        #expect(ledger.next == third.upperBound)
    }

    // MARK: - Support

    private func batch(_ commands: [[String]], bail: Bool = false) -> [String: JSONValue] {
        ["commands": .array(commands.map { .array($0.map(JSONValue.string)) }), "bail": .bool(bail)]
    }

    private func call(_ tool: any BridgeToolHandling, _ params: [String: JSONValue]) async throws -> BridgeToolResult {
        await tool.call(
            MCPRequest(id: .integer(1), method: tool.tool.name, params: .object(params)),
            as: BridgeIdentity(sessionID: SessionID("s"), workspaceID: WorkspaceID("w"), role: .workspace),
            store: try makeTestStore("browser-batch")
        )
    }

    private func prefixed(_ tool: String) -> String { BridgeToolApproval.toolPrefix + tool }

    private func grant(_ tool: String) -> PermissionGrant {
        PermissionGrant(repoID: RepoID("r"), toolName: prefixed(tool))
    }

    /// The question as the CLI asks it, with the whole-tool rule it suggests for any MCP tool.
    private func ask(_ commands: [[String]]) -> PermissionAsk {
        let name = prefixed("browser_batch")
        return PermissionAsk(
            requestID: "r",
            toolName: name,
            input: .object(batch(commands)),
            suggestions: [
                PermissionSuggestion(type: "addRules", behavior: "allow", rules: [PermissionRule(toolName: name)]),
            ]
        )
    }

    /// A tool that says when it has answered, for a caller that has gone and cannot be told.
    private struct Watched: BridgeToolHandling {
        let inner: BrowserBatchTool
        let finished: @Sendable () async -> Void
        var tool: BridgeTool { inner.tool }
        var roles: Set<BridgeRole> { inner.roles }

        func call(_ request: MCPRequest, as identity: BridgeIdentity, store: Store) async -> BridgeToolResult {
            let result = await inner.call(request, as: identity, store: store)
            await finished()
            return result
        }
    }

    private actor Recorder {
        private(set) var commands: [BrowserPaneCommand] = []
        private let refused: [BrowserPaneCommand]
        private let state: JSONValue

        init(refusing refused: [BrowserPaneCommand] = [], reading state: JSONValue = .object([:])) {
            self.refused = refused
            self.state = state
        }

        func answer(_ command: BrowserPaneCommand) -> BrowserPaneAnswer {
            commands.append(command)
            if refused.contains(command) { return .refused("No.") }
            if case .read = command { return .reported(state) }
            return .told("Done.")
        }
    }

    /// A clock that moves on by one step every time it is read.
    private final class SteppingClock: @unchecked Sendable {
        private let lock = NSLock()
        private let step: Duration
        private var instant = ContinuousClock.now

        init(step: Duration) { self.step = step }

        func next() -> ContinuousClock.Instant {
            lock.withLock {
                defer { instant += step }
                return instant
            }
        }
    }
}
