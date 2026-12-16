import Testing
@testable import BloomCore

/// Which pane `pane_close` closes, and whether closing it closes its tab.
///
/// The first and third tests are the exchange that forced this: a browser split beside the chat was
/// closed, which ejected it into a tab of its own, and from then on the agent got "There is no
/// browser open in the tab in front" while the chat was in front, and "That is the only pane
/// open" once the reader had clicked onto the browser, with the chat's tab right beside it.
@Suite("Closing a pane from the bridge")
struct PaneClosureTests {
    private let chat = PaneContent.chat(SessionID("chat"))
    private let browser = PaneContent.tool("browser")
    private let notes = PaneContent.tool("notes")

    private func pane(
        _ content: PaneContent, _ kind: PaneKind?, number: Int? = nil, byAgent: Bool = true
    ) -> PaneMap.Pane {
        PaneMap.Pane(
            layoutPane: content.id, content: content, kind: kind, number: number,
            openedByAgent: byAgent
        )
    }

    private func alone(
        _ content: PaneContent, _ kind: PaneKind?, number: Int? = nil, byAgent: Bool = true
    ) -> PaneMap.Tab {
        PaneMap.Tab(
            root: content,
            panes: [pane(content, kind, number: number, byAgent: byAgent)],
            focus: content.id
        )
    }

    /// The chat and the browser it was split beside, now two tabs.
    private func chatAndBrowser(front: PaneContent, byAgent: Bool = true) -> PaneMap {
        PaneMap(
            tabs: [alone(chat, .chat), alone(browser, .browser, number: 1, byAgent: byAgent)],
            front: front
        )
    }

    /// The chat with a browser split beside it, in one tab.
    private func split(byAgent: Bool) -> PaneMap {
        let tab = PaneMap.Tab(
            root: chat,
            panes: [pane(chat, .chat), pane(browser, .browser, number: 1, byAgent: byAgent)],
            focus: chat.id
        )
        return PaneMap(tabs: [tab], front: chat)
    }

    @Test("a browser in a tab behind the one in front is reached by its pane_list number")
    func reachesABrowserBehindTheFront() {
        let plan = PaneClosure.plan(
            PaneCloseRequest(kind: .browser, number: 1), in: chatAndBrowser(front: chat)
        )
        #expect(plan == .closeTab(browser, kind: .browser))
    }

    @Test("a browser behind the front is reached by kind alone when it is the only one")
    func reachesTheOnlyBrowserByKind() {
        let plan = PaneClosure.plan(PaneCloseRequest(kind: .browser), in: chatAndBrowser(front: chat))
        #expect(plan == .closeTab(browser, kind: .browser))
    }

    @Test("the last pane of a tab closes the tab while the chat's tab remains")
    func closesALoneTabBesideAnother() {
        let plan = PaneClosure.plan(PaneCloseRequest(), in: chatAndBrowser(front: browser))
        #expect(plan == .closeTab(browser, kind: .browser))
    }

    @Test("the workspace's very last pane stays")
    func keepsTheLastPane() {
        let map = PaneMap(tabs: [alone(chat, .chat)], front: chat)
        guard case .refused(let sentence) = PaneClosure.plan(PaneCloseRequest(), in: map) else {
            Issue.record("the last pane was closed")
            return
        }
        #expect(sentence.contains("last pane"))
    }

    @Test("a browser an agent split in is closed in one call")
    func closesAnAgentBrowserInASplit() {
        let plan = PaneClosure.plan(PaneCloseRequest(kind: .browser), in: split(byAgent: true))
        #expect(plan == .closeTab(browser, kind: .browser))
    }

    @Test("a browser the person split in only leaves the split")
    func ejectsAPersonsBrowserFromASplit() {
        let plan = PaneClosure.plan(PaneCloseRequest(kind: .browser), in: split(byAgent: false))
        guard case .eject(let pane, let tab, _) = plan else {
            Issue.record("the person's browser was not just taken out of the split")
            return
        }
        #expect(pane == browser.id)
        #expect(tab == chat)
    }

    @Test("a chat in a split only leaves the split, and is never archived from there")
    func ejectsAChatFromASplit() {
        let plan = PaneClosure.plan(PaneCloseRequest(kind: .chat), in: split(byAgent: true))
        guard case .eject(let pane, _, _) = plan else {
            Issue.record("the chat in the split was closed")
            return
        }
        #expect(pane == chat.id)
    }

    @Test("a browser the person opened, alone in its tab, is refused")
    func refusesAPersonsBrowser() {
        let plan = PaneClosure.plan(
            PaneCloseRequest(kind: .browser), in: chatAndBrowser(front: chat, byAgent: false)
        )
        guard case .refused(let sentence) = plan else {
            Issue.record("the person's browser was closed")
            return
        }
        #expect(sentence.contains("not opened by an agent"))
    }

    /// A chat is the one content a tab may show in two panes at once. Taking one of the two out
    /// leaves the chat on screen, so it is a split like any other rather than the last pane.
    @Test("a chat shown in both panes of the only tab loses one of them")
    func ejectsOneOfTwoViewsOfAChat() {
        let twice = PaneMap.Tab(
            root: chat,
            panes: [
                PaneMap.Pane(layoutPane: "left", content: chat, kind: .chat),
                PaneMap.Pane(layoutPane: "right", content: chat, kind: .chat),
            ],
            focus: "right"
        )
        let plan = PaneClosure.plan(PaneCloseRequest(), in: PaneMap(tabs: [twice], front: chat))
        guard case .eject(let pane, _, _) = plan else {
            Issue.record("one view of a chat shown twice was not simply taken out")
            return
        }
        #expect(pane == "right")
    }

    @Test("a chat alone in its tab closes its tab while another tab remains")
    func closesALoneChat() {
        let other = PaneContent.chat(SessionID("other"))
        let map = PaneMap(tabs: [alone(chat, .chat), alone(other, .chat)], front: other)
        #expect(PaneClosure.plan(PaneCloseRequest(), in: map) == .closeTab(other, kind: .chat))
    }

    @Test("a terminal an agent opened is closed by its pane_list number from behind the front")
    func closesATerminalByNumber() {
        let terminal = PaneContent.tool("terminal")
        let map = PaneMap(tabs: [alone(chat, .chat), alone(terminal, .terminal, number: 1)], front: chat)
        let plan = PaneClosure.plan(PaneCloseRequest(kind: .terminal, number: 1), in: map)
        #expect(plan == .closeTab(terminal, kind: .terminal))
    }

    @Test("the notes are refused even when they are the focused pane")
    func refusesTheNotes() {
        let map = PaneMap(tabs: [alone(chat, .chat), alone(notes, nil)], front: notes)
        guard case .refused = PaneClosure.plan(PaneCloseRequest(), in: map) else {
            Issue.record("the notes were closed")
            return
        }
    }

    @Test("a number nothing carries is refused and sends the caller back to pane_list")
    func refusesAStaleNumber() {
        let plan = PaneClosure.plan(
            PaneCloseRequest(kind: .browser, number: 2), in: chatAndBrowser(front: chat)
        )
        guard case .refused(let sentence) = plan else {
            Issue.record("a browser that does not exist was closed")
            return
        }
        #expect(sentence.contains("pane_list"))
    }

    @Test("two browsers behind the front need a number")
    func asksWhichOfSeveral() {
        let other = PaneContent.tool("other")
        let map = PaneMap(
            tabs: [alone(chat, .chat), alone(browser, .browser, number: 1), alone(other, .browser, number: 2)],
            front: chat
        )
        guard case .refused(let sentence) = PaneClosure.plan(PaneCloseRequest(kind: .browser), in: map) else {
            Issue.record("one of two browsers was picked without being named")
            return
        }
        #expect(sentence.contains("'browser'"))
    }

    @Test("the tab in front wins over a browser elsewhere")
    func prefersTheFront() {
        let other = PaneContent.tool("other")
        let map = PaneMap(
            tabs: [alone(browser, .browser, number: 1), alone(other, .browser, number: 2)],
            front: other
        )
        #expect(PaneClosure.plan(PaneCloseRequest(kind: .browser), in: map) == .closeTab(other, kind: .browser))
    }

    // MARK: - Reading the arguments

    private func read(_ arguments: [String: JSONValue]) -> Result<PaneCloseRequest, PaneRefusal> {
        PaneCloseTool.read(MCPRequest(id: .integer(1), method: "pane_close", params: .object(arguments)))
    }

    @Test("a browser number stands for its kind")
    func aNumberImpliesItsKind() {
        #expect(read(["browser": .integer(2)]) == .success(PaneCloseRequest(kind: .browser, number: 2)))
        #expect(read(["terminal": .integer(1)]) == .success(PaneCloseRequest(kind: .terminal, number: 1)))
    }

    @Test("a number that contradicts the kind, or both numbers at once, is refused")
    func refusesContradictions() {
        guard case .failure = read(["kind": .string("chat"), "browser": .integer(1)]) else {
            Issue.record("a chat was asked for by a browser number")
            return
        }
        guard case .failure = read(["browser": .integer(1), "terminal": .integer(1)]) else {
            Issue.record("two panes were named at once")
            return
        }
    }
}
