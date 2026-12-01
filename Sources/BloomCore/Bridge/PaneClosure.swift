import Foundation

/// What `pane_close` was asked to close: a kind, a number `pane_list` printed, both or neither.
public struct PaneCloseRequest: Sendable, Equatable {
    public var kind: PaneKind?
    /// A browser's or a terminal's number from `pane_list`. Only meaningful with one of those kinds.
    public var number: Int?

    public init(kind: PaneKind? = nil, number: Int? = nil) {
        self.kind = kind
        self.number = number
    }
}

/// The workspace's tabs as `pane_close` needs to see them, read off the window by the app.
public struct PaneMap: Sendable, Equatable {
    public struct Pane: Sendable, Equatable {
        /// The pane's name in its tab's `SplitLayout`.
        public let layoutPane: String
        public let content: PaneContent
        /// Nil for the changed files and the notes, which no tool may name and so none may close.
        public let kind: PaneKind?
        /// The number `pane_list` prints beside a browser or a terminal.
        public let number: Int?
        /// Whether an agent opened this browser or terminal through the bridge. Only those may
        /// have their tab closed: a shell or a page the person opened is theirs.
        public let openedByAgent: Bool

        public init(
            layoutPane: String, content: PaneContent, kind: PaneKind?, number: Int? = nil,
            openedByAgent: Bool = false
        ) {
            self.layoutPane = layoutPane
            self.content = content
            self.kind = kind
            self.number = number
            self.openedByAgent = openedByAgent
        }
    }

    public struct Tab: Sendable, Equatable {
        public let root: PaneContent
        public let panes: [Pane]
        public let focus: String

        public init(root: PaneContent, panes: [Pane], focus: String) {
            self.root = root
            self.panes = panes
            self.focus = focus
        }
    }

    /// In strip order.
    public let tabs: [Tab]
    /// The tab the reader is looking at.
    public let front: PaneContent?

    public init(tabs: [Tab], front: PaneContent?) {
        self.tabs = tabs
        self.front = front
    }
}

/// What the app does to answer one `pane_close`.
public enum PaneClosePlan: Sendable, Equatable {
    /// Take one pane out of a split tab. What it held goes back to the strip as a tab of its own,
    /// exactly as the pane's own close control does it. `confirmation` is what the model is told.
    case eject(pane: String, from: PaneContent, confirmation: String)
    /// Close what the pane shows, everywhere it is shown, as the strip's close button does.
    case closeTab(PaneContent, kind: PaneKind)
    case refused(String)
}

/// Which pane `pane_close` means, anywhere in the workspace, and what closing it amounts to.
///
/// It used to look only at the tab in front and to refuse any tab with a single pane. Both
/// refusals came back together in one exchange: an agent split a browser beside its chat, closed
/// it, which ejected the browser into a tab of its own as the close control does, and then could
/// neither reach it ("There is no browser open in the tab in front") nor, once the reader had
/// clicked onto it, close it ("That is the only pane open") while the chat's tab stood next to it.
/// The only column that must not be emptied is the workspace's last one, and the only tabs it
/// closes are chats (through `chat_close`'s checks) and the browsers and terminals an agent opened.
public enum PaneClosure {
    public static func plan(_ request: PaneCloseRequest, in map: PaneMap) -> PaneClosePlan {
        let found: (tab: PaneMap.Tab, pane: PaneMap.Pane)
        switch target(of: request, in: map) {
        case .failure(let refusal): return .refused(refusal.sentence)
        case .success(let target): found = target
        }

        guard let kind = found.pane.kind else {
            return .refused(
                "That pane holds the changed files or the notes, which are the reader's own. "
                    + "Nothing was closed."
            )
        }
        let isAgentTool = kind != .chat && found.pane.openedByAgent
        let isSplit = found.tab.panes.count > 1

        // A browser or terminal the agent opened goes in one call, split or not. A chat in a split
        // only leaves it: archiving a chat is `chat_close`'s to decide, and the chat beside a
        // split is usually the caller's own, still running.
        if isSplit && !isAgentTool {
            return .eject(
                pane: found.pane.layoutPane,
                from: found.tab.root,
                confirmation: ejected(kind)
            )
        }
        guard kind == .chat || isAgentTool else {
            return .refused(
                "That \(kind.title.lowercased()) was not opened by an agent through Bloom, so Bloom "
                    + "will not close it. Nothing was closed."
            )
        }
        guard map.tabs.flatMap(\.panes).contains(where: { $0.content != found.pane.content }) else {
            return .refused(
                "That is the last pane open in this workspace, and Bloom will not leave it empty. "
                    + "Open something else first, or leave this one."
            )
        }
        return .closeTab(found.pane.content, kind: kind)
    }

    private static func ejected(_ kind: PaneKind) -> String {
        let noun = kind.title.lowercased()
        guard kind != .chat else {
            return "Took the chat out of the split. The chat is still open; chat_close closes it."
        }
        return "Took the \(noun) out of the split. It was not opened by an agent through Bloom, so "
            + "it stays open as a tab of its own."
    }

    private typealias Target = (tab: PaneMap.Tab, pane: PaneMap.Pane)

    private static func target(
        of request: PaneCloseRequest, in map: PaneMap
    ) -> Result<Target, PaneRefusal> {
        guard let kind = request.kind else { return focused(in: map) }
        let all = map.tabs.flatMap { tab in
            tab.panes.filter { $0.kind == kind }.map { (tab: tab, pane: $0) }
        }
        let noun = kind.title.lowercased()

        if let number = request.number {
            guard let match = all.first(where: { $0.pane.number == number }) else {
                return .failure(
                    PaneRefusal(
                        "There is no \(noun) \(number) in this workspace. The numbers change when "
                            + "a tab is closed, so call pane_list again. Nothing was closed."
                    )
                )
            }
            return .success(match)
        }

        // The tab in front first, so "close the browser" still means the one the reader can see.
        if let inFront = all.first(where: { $0.tab.root == map.front }) { return .success(inFront) }
        guard all.count <= 1 else { return .failure(ambiguity(kind, count: all.count)) }
        guard let only = all.first else {
            return .failure(
                PaneRefusal("There is no \(noun) open in this workspace. Nothing was closed.")
            )
        }
        return .success(only)
    }

    private static func focused(in map: PaneMap) -> Result<Target, PaneRefusal> {
        guard let tab = map.tabs.first(where: { $0.root == map.front }),
              let pane = tab.panes.first(where: { $0.layoutPane == tab.focus }) ?? tab.panes.first
        else {
            return .failure(PaneRefusal("There is nothing open in this workspace to close."))
        }
        return .success((tab: tab, pane: pane))
    }

    private static func ambiguity(_ kind: PaneKind, count: Int) -> PaneRefusal {
        let noun = kind.title.lowercased()
        let howToChoose = switch kind {
        case .browser, .terminal: "pass '\(kind.rawValue)' with the number pane_list gives it"
        case .chat: "close one by its id with chat_close"
        }
        return PaneRefusal(
            "There are \(count) \(noun)s open and none in the tab in front, so \(howToChoose). "
                + "Nothing was closed."
        )
    }
}
