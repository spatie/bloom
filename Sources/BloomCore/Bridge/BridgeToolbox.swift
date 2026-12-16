import Foundation

/// Every tool the bridge serves, and the only place a new one is added.
///
/// A list of handlers rather than a switch. A switch
/// would put each in three places: the listing, the dispatch and the role gate. Here a tool is one
/// type, and it carries its own gate. See `docs/BRIDGE.md` for the whole surface and who may reach
/// it.
public struct BridgeToolbox: Sendable {
    public let handlers: [any BridgeToolHandling]
    /// What an agent reaching this toolbox is told about where it is running, before it asks. Nil
    /// on the owner's own Mac, where the agent is already in the place it can see. See
    /// `BridgeBriefing`.
    public let briefing: String?

    public init(handlers: [any BridgeToolHandling], briefing: String? = nil) {
        self.handlers = handlers
        self.briefing = briefing
    }

    /// What a `BridgeServer` built without the app serves: everything that needs no seam back
    /// into the app, which is every test that did not ask for more.
    ///
    /// `whoami` came first and came alone, because it needs no runner, no writes and no parentage,
    /// so it proved the transport and the identity mapping before any of the machinery the rest
    /// need existed.
    ///
    /// One thing the live run measured that the tools after this one have to answer: **a bridge
    /// call raises a permission question like any other tool call.** On claude 2.1.238, under
    /// `acceptEdits`, calling `whoami` produced an ask for `mcp__bloom-workspace-bridge__whoami`
    /// and the turn stopped until it was answered. That matters because the reason the bridge is
    /// MCP rather than a CLI the agent shells out to was partly that a shell command goes through
    /// the permission machinery; being an MCP tool does not exempt it. An agent that has to call
    /// a bridge tool unattended therefore needs an answer of its own, either a grant Bloom makes
    /// for its own tools or an allow rule in that agent's settings. `BridgeToolApproval` is
    /// where that was answered, and its head says which tools Bloom answers for and why the rest
    /// are not on the list. See `LiveBridgeTests`.
    ///
    /// `mail_send`, `mail_list`, `mail_read`, `workspace_start`, `workspace_archive`,
    /// `workspace_hold`, `workspace_merge`, `reveal`, the chat mutation tools and the pane and tab tools are the
    /// exceptions and are added by `AppModel.bridgeToolbox()`, because the mail tools must reach
    /// this app's live bundled inbox, and starting a workspace has to
    /// reach the main-actor graph that runs one, asking one to merge has to reach the same path
    /// the Merge button takes, moving the selection is the window's own, and a pane is a thing the
    /// window owns; see `WorkspaceStarting`, `WorkspaceMergeRequesting`, `Revealing`,
    /// `ChatCreating`, `ChatClosing`, `ChatRenaming`, `PaneOpening`, `PaneSplitting`, `PaneClosing`, `PaneRenaming`, `PaneListing`,
    /// `BrowserPaneCommanding`, `MediaShowing`, `WorkspaceTabListing`,
    /// `WorkspaceTabSelecting`, `CrewStarting`, `CrewSaying` and `CrewStopping`.
    /// The pane and browser readers need the window too: a `WKWebView` is part of the UI graph,
    /// as is the tab strip. Which tab a workspace is in exists only in memory on the main actor.
    public static let standard = BridgeToolbox(handlers: [
        WhoamiTool(),
        ProjectSetupGuideTool(),
        ProjectListTool(),
        ProjectAddTool(),
        ProjectHideTool(),
        ProjectUnhideTool(),
        WorkspaceListTool(),
        ChatListTool(),
        ChatReadTool(),
        // A worktree read through git and nothing else, so no seam: the review pane's own
        // functions, called from here. See `WorkspaceDiffTool`.
        WorkspaceDiffTool(),
        // A name is one column of one row, so this needs no seam into the window either: the
        // sidebar hears about it through the store's update hook, the way it hears about a rename
        // typed into the row itself. See `WorkspaceRenameTool`.
        WorkspaceRenameTool(),
        // Rows in `workspace_references` only; the band hears through the update hook.
        WorkspaceReferenceListTool(),
        WorkspaceReferenceAddTool(),
        WorkspaceReferenceUpdateTool(),
        WorkspaceReferenceRemoveTool(),
        // A quick prompt is a row in `quick_prompt` and nothing else, so all four reach the store
        // directly and none of them needs a seam into the window: the panel finds out through the
        // update hook, the way it would about a write made anywhere else. See `QuickPromptCall`.
        QuickPromptListTool(),
        QuickPromptCreateTool(),
        QuickPromptUpdateTool(),
        QuickPromptDeleteTool(),
        // The one of the four crew tools that only reads. A crew is rows in `sessions` joined by
        // `parent_session_id`, so listing one reaches nothing but the store. The other three are
        // bound in `AppModel.bridgeToolbox()`, because starting a chat, sending a turn into one
        // and stopping one all happen in the main-actor graph that owns the runners: see
        // `CrewStarting`, `CrewSaying` and `CrewStopping` in `CrewSeam`.
        AgentListTool(),
    ])

    /// The tools a caller may see. Sorted by name so `tools/list` is stable between calls, which
    /// is one fewer thing to wonder about when a transcript is read back.
    public func tools(for role: BridgeRole) -> [BridgeTool] {
        let reachable = handlers.filter { $0.roles.contains(role) }
        let offered = Set(reachable.map(\.tool.name))
        return reachable.map { $0.tool(offering: offered) }.sorted { $0.name < $1.name }
    }

    /// The handler for a call, or nil when there is none this caller may reach. A tool that exists
    /// but is refused to this role answers nil exactly as an unknown name does, so the refusal
    /// cannot be read as a hint that something is there.
    public func handler(named name: String, for role: BridgeRole) -> (any BridgeToolHandling)? {
        handlers.first { $0.tool.name == name && $0.roles.contains(role) }
    }
}
