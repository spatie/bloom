import Foundation

/// `browser_batch`: several browser commands in one call, run in order.
///
/// It is `agent-browser batch`, matched against version 0.45.0 rather than remembered: the same
/// `commands` and `bail`, carrying on past a failure unless `bail` is set, an unknown command
/// failing in its turn rather than refusing the batch, a wait that runs out counting as a failure,
/// and the whole answer marked as an error when anything in it failed.
///
/// **It is a loop over the seam the single tools use, and adds no power of its own.** Each command
/// is a `BrowserPaneCommand` handed to the same closure, so the pane is chosen again, the page
/// settles again and 1Password's pages are refused again, once per command.
///
/// What makes it safe to write every reference down in advance is `BrowserRefLedger`, and what
/// makes allowing one no wider than allowing its parts is `BrowserBatchPermission`.
public struct BrowserBatchTool: BridgeToolHandling {
    private let drive: BrowserPaneCommanding
    private let now: @Sendable () -> ContinuousClock.Instant

    public init(_ drive: @escaping BrowserPaneCommanding) {
        self.init(drive, now: { ContinuousClock.now })
    }

    init(
        _ drive: @escaping BrowserPaneCommanding, now: @escaping @Sendable () -> ContinuousClock.Instant
    ) {
        self.drive = drive
        self.now = now
    }

    /// How long a batch may go on starting commands.
    ///
    /// An MCP client gives up on a call that takes too long, and one that gives up in the middle
    /// of a batch leaves the model not knowing which half happened. A minute is the shortest limit
    /// a supported client is expected to have, and a command may spend ten seconds of it waiting
    /// for a page to settle.
    static let budget = Duration.seconds(45)

    public let tool = BridgeTool(
        name: BrowserPaneToolName.batch,
        description: """
            Run several commands in a browser pane in one call, in order, and get every answer \
            back. Use it when you already know the next few steps, such as filling in a form and \
            submitting it. When a step depends on what the one before it shows, use the single \
            browser_ tools.

            'commands' is a list of commands, each a list of strings, written as agent-browser \
            writes them:
            ["open", "http://localhost:3000"], ["reload"], ["snapshot"], ["click", "@e1"], \
            ["fill", "@e2", "some text"], ["press", "Enter"], ["press", "Tab", "@e2"], ["wait"], \
            ["wait", "#done"], ["wait", "--text", "Saved", "--timeout", "5000"], \
            ["wait", "--url", "/orders"], ["text"], ["read"], ["scroll", "down", "2"], \
            ["screenshot"], ["console", "--errors"], ["network", "/api/"].
            Each does what the browser_ tool of that name does ('open' is browser_go, and waits \
            for the page to load). A scroll is in screenfuls and a timeout in milliseconds. At most \
            \(BrowserBatchCommand.limit) commands.

            'bail' stops at the first command that fails. Without it the rest still run, so set it \
            whenever a later command only makes sense if the earlier ones worked.

            \(BrowserPaneArgument.sentence)

            References come from a snapshot you have already read. Once another page has loaded \
            they fail without doing anything. When a step only changes the view of the same page, as \
            a wizard does, a control there with the same role and name is taken for the one you \
            named. So end the batch at the step that changes the view, with a snapshot after it.

            \(BrowserActingSentence.text) Ask before a batch that deletes, pays, sends or publishes.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "browser": BrowserPaneArgument.schema,
                "commands": .object([
                    "type": .string("array"),
                    "minItems": .integer(1),
                    "maxItems": .integer(BrowserBatchCommand.limit),
                    "items": .object([
                        "type": .string("array"),
                        "minItems": .integer(1),
                        "items": .object(["type": .string("string")]),
                    ]),
                    "description": .string("The commands, each as [\"click\", \"@e1\"]."),
                ]),
                "bail": .object([
                    "type": .string("boolean"),
                    "description": .string("Stop at the first command that fails. Off by default."),
                ]),
            ]),
            "required": .array([.string("commands")]),
        ])
    )

    public let roles = BrowserPaneRun.roles

    public func call(
        _ request: MCPRequest, as identity: BridgeIdentity, store: Store
    ) async -> BridgeToolResult {
        guard let workspaceID = identity.workspaceID else {
            return .failure(BridgeWorkspaceScope.refusal(tool: tool.name, doing: "acts on a browser pane in"))
        }
        let browser: Int?
        switch PaneNumberArgument.browser.parse(request.param("browser")) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let number): browser = number
        }
        let bail: Bool
        switch request.param("bail") {
        case .none, .null: bail = false
        case .bool(let flag): bail = flag
        default: return .failure("'bail' is true or false.")
        }
        let commands: [BrowserBatchCommand]
        switch BrowserBatchCommand.list(request.param("commands")) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let list): commands = list
        }

        let turn = await BrowserBatchTurn(chat: identity.sessionID, store: store)
        var report = BrowserBatchReport(asked: commands.count)
        let deadline = now() + Self.budget
        for command in commands {
            if let reason = await turn.reasonToStop() {
                report.stopped = reason
                break
            }
            let left = deadline - now()
            guard left > .zero else {
                report.stopped = "The batch ran out of time, so the rest was not run. Send it again "
                    + "as a batch of its own."
                break
            }
            let answer = await run(command, on: browser, in: workspaceID, within: left)
            let failed = report.add(answer, to: command)
            if failed, bail, report.ran < commands.count {
                report.stopped = "Stopped at the failure, because 'bail' is set."
                break
            }
        }
        return report.result
    }

    private func run(
        _ command: BrowserBatchCommand, on browser: Int?, in workspaceID: WorkspaceID, within left: Duration
    ) async -> BrowserPaneAnswer {
        switch command.command(on: browser) {
        case .failure(let refusal):
            return .refused(refusal.sentence)
        case .success(.wait(_, let wait)):
            return await drive(.wait(browser, wait.atMost(left)), workspaceID)
        case .success(let order):
            let answer = await drive(order, workspaceID)
            guard order.startsLoad, case .told = answer else { return answer }
            return await arrival(on: browser, in: workspaceID, within: left)
        }
    }

    /// Waits for the page an `open` or a `reload` asked for. On its own `browser_go` answers at
    /// once and leaves the waiting to the next call, and here the next call is already written.
    private func arrival(
        on browser: Int?, in workspaceID: WorkspaceID, within left: Duration
    ) async -> BrowserPaneAnswer {
        let waited = await drive(.wait(browser, BrowserWait(condition: .load).atMost(left)), workspaceID)
        guard case .told = waited else { return waited }
        guard case .reported(let state) = await drive(.read(browser), workspaceID),
              let failure = state["failed_to_load"]?.stringValue else { return .told("The page loaded.") }
        return .refused("The page did not load: \(failure)")
    }
}

/// The turn a batch was asked for in, and whether anything has happened to it that should end it.
///
/// `BridgeCall` is the answer for an agent whose process ends with the turn, or that withdraws
/// the call. Codex and Grok keep their process, so a chat in Bloom is asked as well: stopped, or
/// written to by a person since, which also covers a new turn begun while a command was still
/// waiting. Somebody who has just written "leave that one" should not watch the batch go on to it.
///
/// **A chat in a terminal has only the first answer.** Bloom hears of neither an Escape nor a
/// message typed there, so a CLI that interrupts a turn without withdrawing its calls leaves the
/// batch running to its end, or to `BrowserBatchTool.budget`.
struct BrowserBatchTurn {
    private let chat: SessionID?
    private let store: Store
    private let lastWord: Int?

    init(chat: SessionID?, store: Store) async {
        self.chat = chat
        self.store = store
        lastWord = await Self.lastWord(in: chat, store: store)
    }

    func reasonToStop() async -> String? {
        let stopped = "The turn was stopped, so the rest was not run."
        guard BridgeCall.isWanted() else { return stopped }
        guard let chat else { return nil }
        guard (try? await store.session(id: chat))?.state != .cancelled else { return stopped }
        guard await Self.lastWord(in: chat, store: store) == lastWord else {
            return "Somebody wrote to this chat meanwhile, so the rest was not run."
        }
        return nil
    }

    private static func lastWord(in chat: SessionID?, store: Store) async -> Int? {
        guard let chat else { return nil }
        return try? await store.lastUserSeq(sessionID: chat)
    }
}

private extension BrowserPaneCommand {
    var startsLoad: Bool {
        switch self {
        case .go, .reload: true
        default: false
        }
    }
}

extension BrowserWait {
    /// The same wait, cut to what is left of the batch it is in.
    func atMost(_ left: Duration) -> BrowserWait {
        let allowed = max(Self.minimumMilliseconds, Int(left / .milliseconds(1)))
        return BrowserWait(condition: condition, milliseconds: min(milliseconds, allowed))
    }
}

/// What a batch did, command by command, as it is told to the model.
struct BrowserBatchReport {
    let asked: Int
    /// Why the batch ended before its last command, when it did.
    var stopped: String?
    private(set) var ran = 0
    private var failures = 0
    private var sections: [String] = []
    private var images: [BridgeToolImage] = []

    init(asked: Int) {
        self.asked = asked
    }

    /// Files one command's answer, and says whether it was a failure.
    mutating func add(_ answer: BrowserPaneAnswer, to command: BrowserBatchCommand) -> Bool {
        ran += 1
        switch answer {
        case .told(let sentence):
            file(command, "ok", sentence)
            return false
        case .reported(let value):
            file(command, "ok", BridgeToolResult.json(value).text)
            return false
        case .pictured(let png, let sentence):
            let image = BridgeToolImage(png: png)
            let total = images.reduce(image.data.count) { $0 + $1.data.count }
            guard total <= BridgeToolImage.maximumBytes else {
                return fail(command, "The pictures of this batch come to more than Bloom will send in one answer.")
            }
            images.append(image)
            file(command, "ok", "Picture \(images.count) below. \(sentence)")
            return false
        case .unmet(let sentence), .refused(let sentence):
            return fail(command, sentence)
        }
    }

    private mutating func fail(_ command: BrowserBatchCommand, _ sentence: String) -> Bool {
        failures += 1
        file(command, "failed", sentence)
        return true
    }

    private mutating func file(_ command: BrowserBatchCommand, _ outcome: String, _ body: String) {
        sections.append("[\(ran)] \(command.label): \(outcome)\n\(body)")
    }

    /// **An answer with a picture in it is never marked as an error.** The model's API takes an
    /// error made of text and nothing else, so the mark would cost the pictures. The first line
    /// counts the failures either way.
    var result: BridgeToolResult {
        var summary = "Ran \(ran) of \(asked) commands, \(failures) failed."
        if let stopped { summary += " \(stopped)" }
        return BridgeToolResult(
            text: ([summary] + sections).joined(separator: "\n\n"),
            isError: (failures > 0 || ran < asked) && images.isEmpty,
            images: images
        )
    }
}
