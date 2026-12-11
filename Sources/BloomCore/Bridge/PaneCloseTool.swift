import Foundation

/// Closing a pane, as the pane's own close control and Cmd+Ctrl+W do it, or what it shows, as the
/// strip's close button does it.
///
/// Injected for the reason `PaneOpening` and `PaneSplitting` are: a bridge handler runs off the
/// main actor and everything that takes a pane off the screen is in the main-actor UI graph. Which
/// pane, and what closing it amounts to, is `PaneClosure.plan`.
public typealias PaneClosing = @Sendable (PaneCloseRequest, WorkspaceID) async -> PaneOutcome

/// `pane_close`: take a pane back off the screen.
///
/// ## Why it exists, having been left out
///
/// `pane_open` and `pane_split` both told the model that closing was the reader's to do, and that
/// was the wrong half of a pair. An agent that can open a browser to show somebody something can
/// see when it is finished with; making the person close it by hand is asking them to tidy up
/// after a tool. Asked for after "close the browser split" was met with "I can't".
///
/// ## What it will not do
///
/// It closes one pane, in the workspace whose agent is asking, and it names what it closed. It
/// will not close the workspace's last pane: a workspace with nothing in its centre column is a
/// window that looks broken. It will not close a review or a notes pane either, which hold the
/// reader's own work rather than the agent's. It closes only the browsers and terminals an agent
/// opened, because closing one stops a shell or unloads a page; one the person opened only leaves
/// a split. A chat goes through `chat_close`'s own checks, so a running chat or the last one stays.
///
/// It takes a kind, or the number `pane_list` prints beside a browser or a terminal, and never a
/// pane id: a model handed pane ids would be closing things by a string it guessed.
public struct PaneCloseTool: BridgeToolHandling {
    private let close: PaneClosing

    public init(_ close: @escaping PaneClosing) {
        self.close = close
    }

    /// The gate the whole workspace-scoped family shares, argued once in `BridgeWorkspaceScope`.
    public let roles = BridgeWorkspaceScope.roles

    public let tool = BridgeTool(
        name: "pane_close",
        description: """
            Close a pane in the workspace you are in. Use it when you opened something to show \
            the person and it has served its purpose, so they are not left tidying up after you.

            'kind' is one of \(PaneOrder.kindList). It finds that pane in the tab in front first, \
            then anywhere in the workspace when there is only one of it. 'browser' or 'terminal' \
            takes the number pane_list prints, and reaches that pane whichever tab it is in. \
            Leave everything out to close the pane the reader is focused on.

            A browser or terminal opened by an agent (pane_open, pane_split, terminal_start) is \
            closed outright, split or not, which stops a terminal's shell. One the person opened \
            only leaves a split and stays open as a tab of its own; alone in its tab it is \
            refused. A chat in a split leaves the split; a chat alone in its tab is closed to \
            Recently Closed, with chat_close's checks (not a running chat, not the last one). \
            The workspace's last pane is never closed, nor the changed files or the notes, \
            which are the reader's own rather than yours. It takes no workspace argument.
            """,
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "kind": .object([
                    "type": .string("string"),
                    "enum": .array(PaneKind.allCases.map { .string($0.rawValue) }),
                    "description": .string(
                        "Which pane to close. Omit for the one the reader is focused on."
                    ),
                ]),
                "browser": .object([
                    "type": .string("integer"),
                    "description": .string("The number pane_list gives the browser to close."),
                ]),
                "terminal": .object([
                    "type": .string("integer"),
                    "description": .string("The number pane_list gives the terminal to close."),
                ]),
            ]),
        ])
    )

    public func call(
        _ request: MCPRequest,
        as identity: BridgeIdentity,
        store: Store
    ) async -> BridgeToolResult {
        guard let workspaceID = identity.workspaceID else {
            return .failure(
                BridgeWorkspaceScope.refusal(tool: "pane_close", doing: "closes a pane in")
            )
        }
        switch Self.read(request) {
        case .failure(let refusal): return .failure(refusal.sentence)
        case .success(let order):
            switch await close(order, workspaceID) {
            case .opened(let sentence): return BridgeToolResult(text: sentence)
            case .refused(let refusal): return .failure(refusal)
            }
        }
    }

    /// The arguments, with a number standing for its kind when the kind is left out.
    static func read(_ request: MCPRequest) -> Result<PaneCloseRequest, PaneRefusal> {
        var kind: PaneKind?
        if let raw = request.stringParam("kind")?.trimmingCharacters(in: .whitespaces),
           !raw.isEmpty {
            guard let named = PaneKind(rawValue: raw) else {
                return .failure(
                    PaneRefusal("Bloom has no pane called '\(raw)'. It opens \(PaneOrder.kindList).")
                )
            }
            kind = named
        }

        let browser: Int?
        let terminal: Int?
        switch PaneNumberArgument.browser.parse(request.param("browser")) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let number): browser = number
        }
        switch PaneNumberArgument.terminal.parse(request.param("terminal")) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let number): terminal = number
        }

        switch (browser, terminal) {
        case (nil, nil):
            return .success(PaneCloseRequest(kind: kind))
        case (let number?, nil):
            return numbered(.browser, number, kind: kind)
        case (nil, let number?):
            return numbered(.terminal, number, kind: kind)
        case (.some, .some):
            return .failure(PaneRefusal("Pass 'browser' or 'terminal', not both. Nothing was closed."))
        }
    }

    private static func numbered(
        _ numberedKind: PaneKind, _ number: Int, kind: PaneKind?
    ) -> Result<PaneCloseRequest, PaneRefusal> {
        guard kind == nil || kind == numberedKind else {
            return .failure(
                PaneRefusal(
                    "'\(numberedKind.rawValue)' numbers a \(numberedKind.title.lowercased()), and "
                        + "'kind' asked for something else. Nothing was closed."
                )
            )
        }
        return .success(PaneCloseRequest(kind: numberedKind, number: number))
    }
}
