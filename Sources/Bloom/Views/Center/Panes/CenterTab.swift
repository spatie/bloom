import Foundation
import BloomCore

/// A tab in the centre column that is not a conversation.
///
/// Chat tabs are `Session` rows in SQLite and stay that way: a conversation is the thing the app
/// exists to keep. A terminal, a browser and a file are not. A shell dies with the process that
/// forked it, a page is one string and a file is one path into a worktree git can be asked about
/// again, so none of them earns a table, a migration or a store. What is worth remembering is only
/// which tabs the user had open, which is small enough to keep in user defaults and cheap enough
/// to lose.
///
/// `review` is the odd one and is deliberately not "a tab per file". A workspace has exactly one
/// of it, and clicking another file points it somewhere else rather than opening a second tab.
/// That is what Conductor does: every diff tab it can make collapses onto one identity, and its
/// label names the range being reviewed rather than the file under the cursor. Reading a change is
/// one activity that walks over many files, so it is one tab, and a strip that grew a tab per file
/// would bury the conversations the strip is mostly for.
struct CenterTab: Identifiable, Hashable, Codable, Sendable {
    /// The kinds themselves are `CenterTabKind` in the core, because whether a kind can be split
    /// is a rule the View menu and `PaneDuplicate` both have to read and the test target cannot
    /// see this file. The alias keeps every `CenterTab.Kind` in the app reading as it always did.
    /// Notes and the review are one per workspace, like each other and unlike the other two: they
    /// are one piece of writing and one reading of a change, not documents you open copies of.
    /// The notes TEXT is not here, it is a row in SQLite. See `WorkspaceNote`.
    typealias Kind = CenterTabKind

    var id: String = newID()
    var workspaceID: WorkspaceID
    var kind: Kind
    var title: String
    /// Browser only, and kept up to date as the user navigates, so reopening the workspace lands
    /// on the page they were looking at rather than back on the dev server's front door.
    var url: String = ""
    /// Browser only: the last title the page reported for itself, tidied by
    /// `BrowserTabTitle.tidy`, and cleared the moment the tab leaves that host. Empty while a
    /// first page loads, and empty for a page that never says what it is.
    ///
    /// Stored with the rest of the tab, so reopening a workspace puts the page's own name back in
    /// the strip on the first frame rather than showing the host for the second the page takes to
    /// load. It is a cache of something the network will say again, which is exactly the sort of
    /// thing user defaults are for.
    var pageTitle: String = ""
    /// Whether `title` is a name somebody typed rather than the one the strip handed out.
    ///
    /// Only a browser tab consults it, and it is the reason it cannot be inferred from the string:
    /// "Browser" is what a new tab is called AND a perfectly good name to type over one, and a tab
    /// whose owner called it Browser must not then start renaming itself from every page it
    /// visits.
    var isNamed: Bool = false
    /// Terminal only: the folder inside the worktree its shell was asked to start in, empty for
    /// the root, which is where every terminal but one opened from a folder row starts.
    ///
    /// Absolute, and read at fork time rather than trusted: a tab outlives the folder under it.
    /// See `FolderTerminal.launchDirectory`.
    var directory: String = ""
    var agentSessionID: SessionID?
    /// Review only: whether this tab stays on the file it was opened with.
    ///
    /// **The workspace's review tab is one tab that walks over many files, and that is still what
    /// clicking a filename gives you.** The head of this type argues that at length and none of it
    /// has changed: a strip that grew a tab per file would bury the conversations the strip is
    /// mostly for. What this adds is the deliberate second gesture. A double click on a file pill,
    /// or Open in New Tab from its menu, says "keep this one where it is", and a pinned tab is
    /// what that opens: it is never the tab `CenterTabStore.showReview` repoints, so the reading
    /// you set aside survives the next filename you click.
    ///
    /// Decoded as false for every tab written before this existed, which is the right answer for
    /// all of them: they are the one shared review.
    var isPinnedToPath: Bool = false
    /// Review only: the file being read, relative to the worktree. Kept here rather than taken
    /// from `WorkspaceModel.selectedFilePath` because that one is only ever a CHANGED file: the
    /// poll drops any selection git no longer reports, which would throw the reader out of a file
    /// they opened from the worktree tree a few seconds after they opened it.
    var path: String = ""
    /// Shared reviews default to a continuous review; an explicit saved choice is retained.
    var showsAllFiles: Bool
    /// A repeated click on the same file still asks the continuous review to scroll back to it.
    var reviewNavigationRevision: Int = 0
    /// Terminal only: the run script this tab was opened for, by its table name under
    /// `scripts.run`, or nil for an ordinary shell.
    ///
    /// The id and never the command. The command is read out of the settings file each time the
    /// script is run, so a tab restored after somebody changed `yarn dev` runs what the file says
    /// now rather than what it said when the tab was made. What choosing the script again does
    /// with this is `RunScriptPick`.
    ///
    /// Here, in user defaults, rather than in a column on `terminal_tabs`: that table is the
    /// bottom panel's, the migration in `CenterTabStore.adoptTerminalTabs` drains it, and nothing
    /// has written a row to it since. Decoded as nil for every tab written before this existed.
    var runScriptID: String?
    /// Whether an agent opened this tab through the bridge. `pane_close` closes only tabs it
    /// opened, so an agent tidying up cannot stop a shell or unload a page the person opened.
    /// Decoded as false for every tab written before this existed, which is the cautious answer.
    var openedByAgent: Bool = false

    /// The glyph that tells the kinds apart in the strip. Chats carry one too now, and the whole
    /// vocabulary is `PaneGlyph`.
    var icon: String {
        switch kind {
        case .terminal: PaneGlyph.terminal
        case .browser: PaneGlyph.browser
        case .review: PaneGlyph.review
        case .notes: PaneGlyph.notes
        }
    }

    /// What a review tab is called when it is empty or reading a file the agent changed. A file
    /// nobody changed is named by `CenterTabStore.displayTitle`, which can see the workspace.
    static let reviewTitle = "All changes"

    /// What the notes tab is called. Fixed, and not renameable: a workspace has one of them and it
    /// is always the same thing, so a name typed over it would only ever be a name for the
    /// workspace, which the sidebar already carries.
    static let notesTitle = PaneNaming.notes

    // MARK: - Decoding

    /// Written out by hand for one reason: a synthesized `Decodable` does not fall back to a
    /// property's default value when the key is missing, it throws. Every tab already written to
    /// user defaults predates `path`, so the synthesized version would have failed on the whole
    /// array and quietly closed every terminal and browser tab the user had open when they next
    /// launched. A field added later has to be read as optional even when it is stored as not.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        workspaceID = try container.decode(WorkspaceID.self, forKey: .workspaceID)
        kind = try container.decode(Kind.self, forKey: .kind)
        title = try container.decode(String.self, forKey: .title)
        url = try container.decodeIfPresent(String.self, forKey: .url) ?? ""
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        pageTitle = try container.decodeIfPresent(String.self, forKey: .pageTitle) ?? ""
        isNamed = try container.decodeIfPresent(Bool.self, forKey: .isNamed) ?? false
        agentSessionID = try container.decodeIfPresent(SessionID.self, forKey: .agentSessionID)
        directory = try container.decodeIfPresent(String.self, forKey: .directory) ?? ""
        // False for every tab written before this existed, which is what all of them are: the one
        // shared review. See `isPinnedToPath`.
        isPinnedToPath = try container.decodeIfPresent(Bool.self, forKey: .isPinnedToPath) ?? false
        runScriptID = try container.decodeIfPresent(String.self, forKey: .runScriptID)
        openedByAgent = try container.decodeIfPresent(Bool.self, forKey: .openedByAgent) ?? false
        showsAllFiles = try container.decodeIfPresent(Bool.self, forKey: .showsAllFiles)
            ?? (kind == .review && !isPinnedToPath)
    }

    init(
        id: String = newID(), workspaceID: WorkspaceID, kind: Kind, title: String,
        url: String = "", path: String = "", pageTitle: String = "", isNamed: Bool = false,
        directory: String = "", isPinnedToPath: Bool = false, agentSessionID: SessionID? = nil,
        runScriptID: String? = nil, openedByAgent: Bool = false
    ) {
        self.runScriptID = runScriptID
        self.openedByAgent = openedByAgent
        self.isPinnedToPath = isPinnedToPath
        self.showsAllFiles = kind == .review && !isPinnedToPath
        self.id = id
        self.workspaceID = workspaceID
        self.kind = kind
        self.title = title
        self.url = url
        self.path = path
        self.pageTitle = pageTitle
        self.isNamed = isNamed
        self.directory = directory
        self.agentSessionID = agentSessionID
    }
}
