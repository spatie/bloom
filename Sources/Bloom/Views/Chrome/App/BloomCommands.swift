import AppKit
import SwiftUI
import BloomCore

/// Keeps keyboard-driven navigation available even when focus is inside a transcript or terminal.
@MainActor
struct BloomCommands: Commands {
    /// The sidebar highlights a new row before activating its centre column. Command actions
    /// read `shortcutModel` so a key pressed in that interval goes to the highlighted worktree.
    private let model: AppModel

    /// Read rather than queried, so the size items grey and ungrey as the sizes and the focus move.
    /// See `TextZoomAvailability`.
    private let zoom = TextZoomAvailability.shared

    /// Read for the same reason `zoom` is: this body is not a view, so the item only greys and
    /// ungreys because an `@Observable` it reads has moved. See `SoftwareUpdater`.
    private let updater = SoftwareUpdater.shared

    /// Nil in every scene but the main window. See `MainWindowFocus`.
    @FocusedValue(\.isMainWindowFocused) private var isMainWindowFocused: Bool?

    /// The row Home or the Archive has highlighted, which is what the Workspace menu acts on when
    /// the sidebar is not pointing at a workspace itself. See `FocusedMenuValues`.
    @FocusedValue(\.focusedWorkspaceRow) private var focusedRow: FocusedWorkspaceRow?

    /// The focused window's Save, when it has one. See `FocusedMenuValues`.
    @FocusedValue(\.sourceFind) private var sourceFind
    @FocusedValue(\.saveAction) private var saveAction: SaveAction?

    @FocusedValue(\.composerTranscript) private var composerTranscript: TranscriptModel?
    @FocusedValue(\.isTypingProse) private var isTypingProse: Bool?

    /// Opens the project settings window, which is a scene rather than a sheet.
    @Environment(\.openWindow) private var openWindow

    /// Which shape the sidebar is in, read from the preference the pane itself writes. See the
    /// View menu's own group for why the item is up here as well as down there.
    @AppStorage(SidebarGrouping.storageKey) private var storedGrouping = SidebarGrouping.fallback.rawValue

    init(model: AppModel) {
        self.model = model
    }

    /// Which project the settings item opens: the selected workspace's, or the only sensible
    /// fallback, which is the first one.
    private var projectSettingsRepo: Repo? {
        model.selectedWorkspace.flatMap(model.repo(for:)) ?? model.repos.first
    }

    var body: some Commands {
        // Bloom's own About window rather than AppKit's panel. `orderFrontStandardAboutPanel` can
        // be handed the bundle's keys and a paragraph of credits and nothing else: no mark, no
        // typeface, no ground. Everything that makes this app recognisable as the one runbloom.app
        // is about lives in exactly those three, so the panel was the wrong shape for what this
        // window has to say. See `AboutWindow`.
        //
        // Replacing rather than adding to, because the item AppKit puts here cannot be pointed
        // somewhere else. The update check below stays a group of its own so the separator between
        // the two is still there.
        CommandGroup(replacing: .appInfo) {
            MenuCommand(.about) {
                AboutWindow.show()
            }
        }

        // Directly under "About Bloom", which is where every Mac app that updates itself puts it
        // and therefore the first place anyone looks. Not in the Help menu, and not in Settings
        // only: the Settings switch decides whether Bloom looks on its own, and this asks now.
        //
        // Absent rather than greyed out on a build that cannot update itself, because a permanently
        // dead menu item invites the same click every time. See `SoftwareUpdate.availability`.
        CommandGroup(after: .appInfo) {
            if case .configured = updater.availability {
                MenuCommand(.checkForUpdates) {
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
            }
        }

        CommandGroup(replacing: .newItem) {
            MenuCommand(.newWorkspace) {
                // `RootView` presents the sheet, and the sidebar and Home already ask for it this
                // way. It is not `openWindow` from here because which project is meant depends on
                // what the main window has selected. See `RootView.presentCreateWorkspace`.
                NotificationCenter.default.post(name: .bloomNewWorkspace, object: nil)
            }

            // Directly under New Workspace, because it starts one, and at the top level of File
            // rather than nowhere. Opening a workspace on somebody else's pull request was a whole
            // feature that could only be found by opening the create sheet, opening its "Start
            // from" control and reading down past a list of branches: two levels in, behind a
            // control most people never press, which is the same as not shipping it.
            //
            // No key equivalent. It is the rarer of the two ways to start a workspace and the item
            // alone is what was missing.
            MenuCommand(.newWorkspaceFromPullRequest) {
                NotificationCenter.default.post(
                    name: .bloomNewWorkspace, object: nil,
                    userInfo: [Notification.bloomPullRequestKey: true]
                )
            }
            .disabled(model.repos.isEmpty)

            // Third in File, which is where `MenuBarCatalogue` says it is. It used to be a
            // `Button` with its own title and its own key in a `Commands` body of its own,
            // contributed `after: .newItem`, which put it LAST in the menu: the table's stated
            // ordering was false for exactly one row, and the row was the one the table could not
            // see. In File rather than beside Settings in the app menu, for the reason that
            // separate body already gave: an item added after `.appSettings` reads better and is
            // also where a second Settings item invites the wrong click.
            MenuCommand(.projectSettings) {
                guard let repo = projectSettingsRepo else { return }
                openWindow(id: RepoSettingsWindow.id, value: repo.id)
            }
            .disabled(projectSettingsRepo == nil)

            // Available even before a project is added. The create sheet opens on Conversation
            // in that case, and the File menu gives it a direct action as well.
            MenuCommand(.newConversation) {
                NotificationCenter.default.post(name: .bloomNewConversationWorkspace, object: nil)
            }

            MenuCommand(.searchFiles) {
                SearchPanelModel.shared.openFiles(app: model)
            }
            .disabled(model.selectedWorkspace == nil)

            MenuCommand(.newSession) {
                guard let workspace = model.shortcutModel else { return }
                NewPane.open(.chat, in: workspace) { WorkspaceTabsStore.shared.select($0, in: workspace) }
            }
            .disabled(model.shortcutModel == nil)

            // The other four things that open a tab in the workspace's centre column, which until
            // now existed only as key equivalents on hidden buttons inside `SessionTabsView`. The
            // `+` at the end of the tab strip listed them and drew their shortcuts, but a `Menu`
            // in a view cannot fire a key equivalent, so the keys were registered a second time on
            // an invisible `ZStack` of buttons. Four bindings with no menu item anywhere is four
            // bindings nobody could discover.
            //
            // The keys moved here rather than being registered here as well. Measured on a
            // reduction of the two registrations, a `CommandMenu` item and a view hierarchy
            // button carrying the same key: the button wins and the menu item never fires. So a
            // second registration would have left four menu items drawn with keys that ran the
            // hidden buttons instead, which is the same feature with more places for it to come
            // apart. The hidden buttons are gone and these carry the keys.
            //
            // All four in File, next to New Session, rather than the review and the notes going to
            // View. They are one family: each opens one of the five kinds of tab a workspace has,
            // and New Session above them opens the fifth. Splitting them would also split
            // Shift+Cmd+T, B, D and N across two menus, and it is the shape of that set that makes
            // it learnable.
            Divider()

            MenuCommand(.newTerminalTab) { openPane(.terminal) }
                .disabled(model.shortcutModel == nil)

            MenuCommand(.newBrowserTab) { openBrowserPane() }
                .disabled(model.shortcutModel == nil)

            // The same key both ways, as the hidden button had it: show me the change, or give me
            // the conversation back. Enabled on any selected workspace rather than only on one
            // with changes, unlike the `+` menu's own row, because half of what this key does is
            // the way back out of a review and a workspace can have a review open with nothing
            // left in it.
            MenuCommand(.showChanges) {
                guard let workspace = model.shortcutModel else { return }
                FileReview.toggle(in: workspace)
            }
            .disabled(model.shortcutModel == nil)

            MenuCommand(.reviewAllFiles) {
                guard let workspace = model.shortcutModel else { return }
                FileReview.openAll(in: workspace)
            }
            .disabled(model.shortcutModel == nil)

            // Shift+Cmd+N, which nothing in Bloom held. It is the initial of the thing, which is
            // what the other three in this group are, and that pattern is the only reason a set
            // of four is easier to remember than four separate facts. Never disabled beyond
            // needing a workspace, because an empty note is exactly what somebody opening this is
            // about to fix.
            MenuCommand(.showNotes) {
                guard let workspace = model.shortcutModel else { return }
                WorkspaceNotes.open(in: workspace)
            }
            .disabled(model.shortcutModel == nil)

            Divider()

            // Renaming a tab existed on the tab's own context menu and on its VoiceOver actions
            // rotor, and in no menu at the top of the screen. It sits above Close Tab because the
            // two are the same noun: this row and the one under it are what you can do to the tab
            // in front. No key, for the reason `WorkspaceMenuItems` gives about Rename.
            MenuCommand(.renameTab) { renameSelectedTab() }
                .disabled(isMainWindowFocused != true || renamableTab == nil)

            // Cmd+W belongs to the tab, not the window, and this used to be Close Session, which
            // is not the same claim. It closed the workspace's active conversation whatever was in
            // front, so on a browser, a review or the notes it ended a chat in some other pane,
            // silently whenever that chat was idle. Four kinds of tab could be opened from the
            // keyboard and none of them could be closed.
            //
            // There is no Close Session beside it, because a conversation IS a tab in this strip
            // and closing one still asks what `SessionClosure` asks. The obvious second half,
            // moving Close Session to Shift+Cmd+W, is not available: that key is the window's own
            // Close and has to stay so. See `WindowDismissal` and `TabClosure`.
            //
            // It belongs to the tab in the MAIN window, though, which is why it is scoped to that
            // scene below. The menu bar is shared with Settings and with each project's settings
            // window, and unscoped this item both closed the wrong thing from those windows and
            // left them with no working Cmd+W of their own.
            MenuCommand(.closeTab) {
                closeSelectedTab()
            }
            // Scoped to the main window as well as to there being a tab, because this item holds
            // Cmd+W for the whole app. See `MainWindowFocus`.
            .disabled(isMainWindowFocused != true || closableTab == nil)

            Divider()

            // One door. It was two, and both of them ended in a project in the sidebar, which is
            // why the second one is gone rather than reworded: whether a folder is added, made or
            // tracked is worked out from the folder. See `StartProjectView`.
            MenuCommand(.startProject) {
                NotificationCenter.default.post(name: .bloomNewProject, object: nil)
            }

            Divider()

            MenuCommand(.openWebClient) { model.openLocalWebInBrowser() }
                .disabled(!model.localWebEnabled || model.localWebAddress == nil)
        }

        // The item this file used to say did not exist. Two views bind Cmd+S (the project settings
        // window's save bar and the inspector's file editor) and the menu bar advertised neither,
        // which is a key equivalent nobody can discover.
        //
        // `.saveItem` is where every Mac app puts it, under the Close group, and having a real one
        // there also gives that placement something to anchor against for the first time.
        //
        // The key is on the item as well as on the button that publishes the action, which is a tie
        // AppKit settles in the view hierarchy's favour: the button wins and this item never fires
        // from the keyboard. That is fine and is why both exist. What this adds is the row, its
        // key drawn where people look for it, and a target for the pointer. Where nothing has
        // published a Save the item is disabled, and a disabled item does not consume its key, so a
        // view that still keeps Cmd+S to itself keeps working. See `FocusedMenuValues`.
        CommandGroup(replacing: .saveItem) {
            MenuCommand(.save) { saveAction?.perform() }
                .disabled(saveAction?.isEnabled != true)
        }

        CommandGroup(after: .pasteboard) {
            // The separator matters more than it looks. `.pasteboard` ends at Select All, so
            // without this the find item sits welded to it and the Edit menu reads as one
            // undivided run of eight items. Every Mac Edit menu keeps find in a group of its own.
            Divider()

            // Beside the pasteboard rather than in the find group, because it is the same kind of
            // act as Copy: take what is selected and put it somewhere. Never disabled, for Find's
            // reason: whether anything is selected is the responder chain's to say, and it says so
            // at the moment the key is pressed rather than when this body was last built.
            MenuCommand(
                .addSelectionToChat,
                title: model.browserLocationTarget == nil ? nil : "Open Location…"
            ) {
                if model.focusBrowserLocation() { return }
                if !SelectionToChat.perform() { NSSound.beep() }
            }

            Divider()

            // The find group every Mac Edit menu has, which this one did not: Cmd+F opened a
            // screen, there was no Cmd+G anywhere in the app, and the terminal's own find bar had
            // never been asked for. A submenu called Find, because that is where Mail, Safari,
            // Preview and Xcode all keep these three.
            Menu("Find") {
                MenuCommand(.find, perform: find)
                    // Never disabled. Whatever is in front either finds in place or falls through
                    // to the search, and which of those it is cannot be read from here anyway:
                    // this body is rebuilt when an `@Observable` moves, and first responder is not
                    // one. See `FindCommand`, which is the rule, and `FindInPlace`, which asks the
                    // responder chain at the moment the key is pressed.
                    .disabled(model.repos.isEmpty && !FindInPlace.isAvailable)

                MenuCommand(.findNext) { step(.nextMatch) }

                MenuCommand(.findPrevious) { step(.previousMatch) }
            }

            // "Search", not "Find Workspace". It searches names, branches, projects and the full
            // text of every transcript on the machine, so the old title named the smaller half of
            // what it does and nobody would have guessed the rest was there. The field it puts the
            // keyboard in says "Search", and one thing wants one name.
            //
            // No ellipsis: it puts the caret in a field that is already on screen rather than
            // raising anything to fill in, which is what the ellipsis promises.
            //
            // Shift+Cmd+F rather than Cmd+F. Cmd+F is the most reflexive keystroke on the platform
            // and it belongs to the pane in front; this is the one that always means the field,
            // which is what somebody in a terminal needs it to mean. Cmd+F still lands here
            // whenever nothing in front can find, so the key that used to open the Search screen
            // still reaches the search.
            // The panel, on a key nothing else in the bar spends. Directly above Search because
            // the two open the same card: this one on the resting list, Search with the
            // Transcripts chip already chosen.
            //
            // A shell keeps Cmd+K to clear its scrollback, which is iTerm's binding and
            // Terminal's, and a focused view is offered a key equivalent before the menu bar is.
            // That is deliberate rather than a gap: somebody inside a terminal reaches the panel
            // with Shift+Cmd+F, which has always meant the whole search. See
            // `MenuBarCatalogueTests.theKeysTheViewsOwn`, which records every such overlap.
            MenuCommand(.quickSearch) {
                SearchPanelModel.shared.open(app: model)
            }

            MenuCommand(.search) {
                NotificationCenter.default.post(name: .bloomFocusSearch, object: nil)
            }
            // Keyed on projects rather than on live workspaces, because search also finds archived
            // ones and a machine whose every workspace is archived still has something to find.
            .disabled(model.repos.isEmpty)
        }

        // How the sidebar is grouped, at the head of the View menu, because what the pane IS comes
        // before what is shown beside it: the items under this split the centre column and toggle
        // the two side columns, all of which are about the window's furniture rather than about
        // the list somebody reads.
        //
        // The same preference the sidebar's own filter menu binds, so the two controls can never
        // disagree. A menu bar is a map of what the app can do, which is the whole reason this is
        // here as well: a shape you can only reach by opening a control at the foot of one pane is
        // a shape most people never find. See `SidebarGrouping`.
        // Splitting the centre column. Cmd+D is deliberately not used: a terminal pane already
        // owns it for splitting shells, and one keystroke that splits two different things
        // depending on where the pointer last was is worse than two that each mean one thing.
        //
        // **The grouping picker is the first thing in this group rather than a group of its own,
        // and that is a limit rather than a preference.** `CommandsBuilder` takes ten members, this
        // body already had ten, and an eleventh compiles locally against the cached build and fails
        // on a clean one with "extra argument in call" pointing at the closing brace of `body`.
        CommandGroup(after: .sidebar) {
            Picker("Group Sidebar By", selection: $storedGrouping) {
                ForEach(SidebarGrouping.allCases, id: \.rawValue) { option in
                    Text(option.title).tag(option.rawValue)
                }
            }

            Divider()

            MenuCommand(.reloadPage) { model.reloadBrowser() }
                .disabled(isMainWindowFocused != true || model.browserReloadTarget == nil)

            Divider()

            splitMenu(.splitRight, axis: .horizontal, symbol: PaneSymbol.splitRight)
            splitMenu(.splitDown, axis: .vertical, symbol: PaneSymbol.splitDown)

            MenuCommand(.closePane, symbol: PaneSymbol.closePane) { closeCentrePane() }
                .disabled(model.shortcutModel == nil)

            // The two a terminal tab's shell tree can do and nothing else in the column can. They
            // were on the AppKit menu a shell returns from `menu(for:)` and nowhere a reader can
            // browse, so the zoom's key was drawn on a menu the app opens on a right click and on
            // no menu at the top of the screen, and stepping focus between panes had no written
            // account anywhere at all.
            //
            // Greyed rather than absent on every other kind of tab, which is what a menu bar does:
            // an item that vanishes cannot teach that the feature exists.
            MenuCommand(.zoomPane, symbol: PaneSymbol.zoomIn) { terminalPane(.toggleZoom) }
                .disabled(!canCommandTerminalPane)

            MenuCommandGroup(.focusPane) {
                ForEach(SplitDirection.allCases, id: \.self) { direction in
                    Button(direction.title) { terminalPane(.focus(direction)) }
                }
            }
            .disabled(!canCommandTerminalPane)

            Divider()

            // Cmd+Shift+[ and ], which is what Safari, Terminal, Xcode and Finder all bind.
            //
            // Every kind of centre tab could already be opened from the keyboard, and none of
            // them could be moved between: the full shortcut grep across this app found 74
            // bindings and not one for `[`, `]`, Ctrl+Tab or Cmd+1, and there was no menu item to
            // carry one. Which tab is next is `TabCycle` in the core, wrapping included.
            MenuCommand(.previousTab) { cycleCentreTab(by: -1) }
                .disabled(!canCycleCentreTabs)

            MenuCommand(.nextTab) { cycleCentreTab(by: 1) }
                .disabled(!canCycleCentreTabs)

            goToTabMenu

            MenuCommand(.navigateBack) { model.stepNavigation(by: -1) }
                .disabled(!model.canStepNavigation(by: -1))

            MenuCommand(.navigateForward) { model.stepNavigation(by: 1) }
                .disabled(!model.canStepNavigation(by: 1))

            Divider()

            // The walk through a change, which used to be two invisible buttons inside
            // `ReviewPaneView` carrying Cmd+Option+J and K with no menu item anywhere. The four tab
            // keys made this move first and wrote down the measurement: a key registered on a
            // hidden button and on a menu item is not a tie, the button wins and the item never
            // fires, so it has to be one or the other. Here it is the menu, which greys itself out
            // when there is nothing to step through and says the keys out loud.
            MenuCommand(.fileBack) {
                guard let workspace = model.shortcutModel else { return }
                SourceNavigation.shared.move(-1, in: workspace)
            }
            .disabled(fileHistory?.canGoBack != true)

            MenuCommand(.fileForward) {
                guard let workspace = model.shortcutModel else { return }
                SourceNavigation.shared.move(1, in: workspace)
            }
            .disabled(fileHistory?.canGoForward != true)

            MenuCommand(.nextChangedFile) { stepChangedFile(1) }
                .disabled(!canStepChangedFiles)

            MenuCommand(.previousChangedFile) { stepChangedFile(-1) }
                .disabled(!canStepChangedFiles)

            Divider()
        }

        CommandGroup(after: .sidebar) {
            MenuCommand(.toggleSidebar) {
                // `NavigationSplitView` owns the sidebar's visibility through the binding RootView
                // holds, not through `toggleSidebar(_:)` on the responder chain, so this goes to
                // RootView rather than to first responder.
                NotificationCenter.default.post(name: .bloomToggleSidebar, object: nil)
            }

            MenuCommand(.toggleInspector) {
                guard model.shortcutModel != nil else { return }
                model.isInspectorVisible.toggle()
            }
            .disabled(model.shortcutModel == nil)

            Divider()

            MenuCommand(.nextWorkspace) {
                model.selectNextWorkspace(offset: 1)
            }
            .disabled(model.workspaces.isEmpty)

            MenuCommand(.previousWorkspace) {
                model.selectNextWorkspace(offset: -1)
            }
            .disabled(model.workspaces.isEmpty)

            MenuCommand(.nextUnread) {
                model.selectNextUnread()
            }
            .disabled(!model.workspaces.contains(where: \.unread))

            // Cmd+Shift+H, not Cmd+0. Cmd+0 is Actual Size on this platform and now belongs to the
            // Zoom group below; two items in one menu cannot share a key equivalent, and the one
            // AppKit finds first would silently have killed the other. Cmd+Shift+H is what Home is
            // bound to in Finder and in Safari anyway, so this is where it should always have been.
            MenuCommand(.goToHome) {
                model.homeFilter.scope = .all
                model.selection = .home
            }
            .disabled(model.selection == .home && model.homeFilter.scope == .all)

            // The title and the key come from the table, like every other row in the bar. Written
            // here as a `Button` with its own string, it was a title nothing could check and a
            // keylessness nothing could compare against the rest of the bar, which is what
            // `MenuCommand`'s header calls the whole point of it. The argument for no key is on
            // the row itself now.
        }

        // Zoom, at the foot of the View menu, where Safari, Preview and Notes all keep it, and
        // named as they name it. "Actual Size" only reads as a way back next to "Zoom In", which
        // is why the whole trio is borrowed rather than Mail's pair of Bigger and Smaller.
        //
        // Each item resolves its own target when it fires. See `TextZoom`.
        CommandGroup(after: .sidebar) {
            Divider()

            MenuCommand(.zoomIn) { TextZoom.zoomIn() }
                .disabled(!zoom.canZoomIn)

            MenuCommand(.zoomOut) { TextZoom.zoomOut() }
                .disabled(!zoom.canZoomOut)

            MenuCommand(.actualSize) { TextZoom.actualSize() }
                .disabled(!zoom.canResetSize)
        }

        // Every item here used to be gated on `AppModel.selectedWorkspace`, which is the sidebar's
        // selection and nothing else. On Home the selection is `.home` and in the Archive it is
        // `.archive`, so a row highlighted in either list left this whole menu greyed out while the
        // user was pointing straight at the workspace it names. What each item acts on now is
        // `WorkspaceMenuSubject` in the core, resolved from the selection and from whichever list
        // has published a row, with the precedence and the archived cases held by its tests.
        CommandMenu("Workspace") {
            // Rename had no menu item at all: it existed on the row context menus alone, which a
            // keyboard-only user reaches only through VoiceOver. No key equivalent, because Finder
            // gives Rename none either and both lists already spend Return on opening a row.
            MenuCommand(.renameWorkspace) {
                guard let workspace = workspace(for: .rename) else { return }
                NotificationCenter.default.post(
                    name: .bloomRenameWorkspace, object: nil,
                    userInfo: [Notification.bloomWorkspaceIDKey: workspace.id.rawValue]
                )
            }
            .disabled(workspace(for: .rename) == nil)

            // The three that were on a workspace row's own menu and in no menu at the top of the
            // screen. They are the row group `WorkspaceMenuItems` describes: none of them touches
            // the checkout, all three are about how the workspace reads in a list.
            //
            // Drawn by the same views the rows draw, rather than by a second copy of each, so one
            // workspace cannot be offered "Pin" in the sidebar and "Unpin" up here. The model is
            // passed rather than read from the environment because a `Commands` body is not in one.
            if let workspace = workspace(for: .pin) {
                WorkspacePinItem(workspace: workspace, app: model)
            } else {
                MenuCommand(.pin) {}.disabled(true)
            }

            if let conversationID = selectedConversationID {
                ConversationOnHoldItem(id: conversationID, app: model)
            } else if let workspace = workspace(for: .onHold) {
                WorkspaceOnHoldItem(workspace: workspace, app: model)
            } else {
                MenuCommand(.onHold) {}.disabled(true)
            }

            if let workspace = workspace(for: .unreadMark) {
                WorkspaceUnreadItem(workspace: workspace, app: model)
            } else {
                MenuCommand(.unreadMark) {}.disabled(true)
            }

            if let workspace = workspace(for: .colour) {
                WorkspaceColourItem(workspace: workspace, app: model)
            } else {
                // A plain dead row rather than an empty submenu. A `Menu` with nothing in it draws
                // a disclosure arrow onto a list that is not there, which reads as broken instead
                // of as unavailable.
                MenuCommand(.colour) {}.disabled(true)
            }

            Divider()

            // Keep Archive disabled in prose editors. Its shortcut also requires Shift because
            // fields without a published focus value must keep Command-Backspace for editing.
            MenuCommand(.archive, title: selectedConversationID == nil ? nil : "Archive Conversation") {
                if let conversationID = selectedConversationID {
                    model.ask.requestClose(conversationID)
                } else if let workspace = workspace(for: .archive) {
                    archive(workspace)
                }
            }
            .disabled((workspace(for: .archive) == nil && selectedConversationID == nil) || isTypingProse == true)

            // The way back, which the menu bar had no item for at all. Before this the only path
            // to `restoreArchived` in the whole app was the undo registered by the archive that
            // had just happened, so a workspace archived yesterday could not be brought back from
            // anywhere. See `ArchivedWorkspaceView` for why reading it and restoring it are two
            // different things.
            MenuCommand(.restore) {
                guard let workspace = restorableWorkspace else { return }
                Task { await model.restore(workspace) }
            }
            .disabled(restorableWorkspace == nil)

            Divider()

            MenuCommand(.openInEditor) {
                guard let workspace = workspace(for: .openInEditor) else { return }
                Reveal.inEditor(workspace.path, repo: workspace.repoID)
            }
            .disabled(workspace(for: .openInEditor) == nil)

            MenuCommand(.revealInFinder) {
                guard let workspace = workspace(for: .revealInFinder) else { return }
                Reveal.inFinder(workspace.path)
            }
            .disabled(workspace(for: .revealInFinder) == nil)

            // The window title's own menu was the only place in the app that put a workspace's
            // name on the clipboard. Above Copy Branch Name because they are one pair and this is
            // the one people mean more often. See `WorkspaceMenuItems`.
            MenuCommand(.copyName) {
                guard let workspace = workspace(for: .copyName) else { return }
                Clipboard.copy(workspace.name)
            }
            .disabled(workspace(for: .copyName) == nil)

            // The one item an archived workspace still answers to. A branch name means something
            // once the worktree has gone, and opening an editor on a path that is not there does
            // not: that pair is the whole of `WorkspaceMenuSubject.allows`.
            MenuCommand(.copyBranchName) {
                guard let workspace = workspace(for: .copyBranchName) else { return }
                Clipboard.copy(workspace.branch)
            }
            .disabled(workspace(for: .copyBranchName) == nil)

            Divider()

            setupItem

            runScriptsMenu

            // The subject's own model rather than the selected one, so a row highlighted on Home
            // stops the agent that row is about. It is `existingModel`, which only reads: a
            // workspace this launch has never opened has no transcript to stop anyway.
            MenuCommand(.stopAgent) {
                stoppableTranscript?.stop()
            }
            .disabled(stoppableTranscript?.isRunning != true)
        }

        CommandGroup(replacing: .help) {
            MenuCommand(.help) {
                NSWorkspace.shared.open(AppSite.helpURL)
            }

            // Replay the wizard from its greeting, not the cached screen from the last visit.
            MenuCommand(.welcome) {
                WelcomeWindow.show(trigger: .firstRun, restarting: true)
            }

            Divider()

            // The two ways to say something back. In the Help menu because that is where a Mac
            // app keeps "how do I reach these people", and next to each other because they are
            // the same gesture aimed at two different answers: one asks for something to be
            // fixed, the other asks for something to be built.
            //
            // Option+Command+F rather than Command+F, which belongs to finding in the pane in
            // front. Feedback keeps this key: it is the one somebody already knows.
            // The sheets themselves are raised from `RootView`, through `FeedbackPresenter`, for
            // the reason the create window is: a menu item cannot present anything, and the draft
            // has to outlive the sheet it was typed into.
            MenuCommand(.sendFeedback) {
                FeedbackPresenter.shared.open(.report)
            }

            MenuCommand(.submitPrompt) {
                FeedbackPresenter.shared.open(.prompt)
            }

            // The third way, and the only one that goes on paper. Below the divider with the other
            // two rather than above it with Help, because this is the same question they
            // answer, how do I reach these people, and a row about an address filed next to the
            // manual would read as documentation about a feature. It is also where somebody looks
            // after meeting the word once in the welcome sequence and wanting the address again.
            MenuCommand(.postcardware) {
                PostcardWindow.show()
            }
        }
    }

    /// Running this repository's setup script in this worktree again.
    ///
    /// In the Workspace menu rather than in the project settings window, and the reason is what
    /// the action needs: a setup script runs in ONE worktree, against ONE port, and writes its
    /// outcome onto ONE workspace row. The settings window is about a project, which usually has
    /// several workspaces open, so a button there would have to guess which of them was meant, or
    /// grow a picker to ask. Here the answer is the workspace the window is already showing.
    ///
    /// It is also where the two people who press it are. One has just read a failure and wants
    /// another go; the transcript's own failed row carries the same action for them, so they never
    /// have to leave the sentence explaining what went wrong. The other has just edited the script
    /// in the project settings window, and comes back to the workspace to try it.
    ///
    /// It is no longer the only menu with it. A workspace row's own menu carries it as well, which
    /// is where somebody who is thinking about one workspace rather than about the app looks
    /// first: this item was in the menu bar alone for long enough that its author went hunting for
    /// it on the row and could not find it. See `WorkspaceMenuItems`.
    ///
    /// Greyed rather than absent while it runs, because the reason it cannot be pressed is that it
    /// is already doing the thing, and an item that vanished mid run would read as the feature
    /// having gone away. That, and the absent case beside it, are `SetupRunOffer` now: the same
    /// item is on a workspace row's own menu, and the two must not word it differently or disagree
    /// about when it can be pressed.
    ///
    /// It asks before it runs, and every control that offers the run asks the same question. See
    /// `SetupRunAlert`.
    @ViewBuilder
    private var setupItem: some View {
        if let workspace = model.shortcutModel, let offer = workspace.setupRunOffer {
            Button(offer.title) { SetupRunAlert.shared.ask(workspace) }
                .disabled(!offer.isEnabled)
        }
    }

    /// The repository's run scripts, each of which runs in a terminal tab named after itself.
    ///
    /// In the Workspace menu because a run script runs in one worktree, against one port, and the
    /// project settings window that defines them is not about any particular workspace. They used
    /// to be tabs in the panel at the bottom of the inspector, each with its own start, stop and
    /// restart bar over a read-only log. A terminal is that and more: Ctrl+C stops the server, Up
    /// and Return start it again, and the pane can be split, moved and put beside the conversation
    /// like every other tab in the column.
    ///
    /// Absent rather than greyed out when the repository has none, because a permanently empty
    /// submenu teaches nothing. See `WorkspaceModel.refreshSettings` for when the list is read.
    @ViewBuilder
    private var runScriptsMenu: some View {
        if let workspace = model.shortcutModel, !workspace.settings.runScripts.isEmpty {
            MenuCommandGroup(.runScripts) {
                ForEach(workspace.settings.runScripts) { script in
                    Button(script.name) { run(script, in: workspace) }
                }
            }

            Divider()
        }
    }

    /// A running script is shown rather than started twice, and a stopped one runs again in the
    /// tab it ran in.
    ///
    /// This used to open a new tab every time, on the argument that two copies of a dev server is
    /// a thing somebody does on purpose. In practice it was the thing nobody meant: the second copy
    /// fights the first for its port, and the error it prints reads as a broken app. So the menu
    /// goes through the same launcher as the title bar's `+`, which is `RunScriptPick`, and a stopped
    /// script keeps its last output above the new run rather than in a tab of its own.
    private func run(_ script: RunScript, in workspace: WorkspaceModel) {
        RunScriptLauncher.shared.pick(script, in: workspace)
    }

    // MARK: - Splitting the centre column

    /// One direction, and the three things that can be put in the half that opens.
    ///
    /// **These two used to be plain items that always duplicated**, so `Cmd+\` on a conversation
    /// showed the same transcript twice and `Cmd+\` on a shell opened another shell, and the split
    /// people actually ask for, a page or a terminal beside the conversation, existed only in the
    /// pane's own right click menu, two levels down, with no key on it and no route from the menu
    /// bar at all. `CenterPaneMenu` says outright that a second copy of a transcript is almost
    /// never the point.
    ///
    /// So the direction and what goes in it are one gesture here too, drawn from the same
    /// `PaneKind` the pane's menu and the title bar's `+` draw theirs from, and doing the same thing:
    /// `NewPane` opens a new one of that kind and the half is filled with it.
    ///
    /// **What that changes about the keystroke, said out loud.** `Cmd+\` and `Shift+Cmd+\` now
    /// mean "another one of these, beside this one" rather than "this one again". On a terminal
    /// that is what they already did. On a browser it opens the address field rather than the page
    /// you were on, and on a conversation it starts a new one rather than showing the same
    /// transcript in both halves. That last is the split the View menu was publishing and nobody
    /// wanted.
    ///
    /// Not greyed on the review or the notes any more, and that is the other half of the same
    /// change. Those two have no second copy of themselves, which is why the duplicate had to
    /// refuse them, but a shell or a page beside a review is perfectly ordinary and the pane's own
    /// menu has always offered it. What has nowhere to go on those tabs is the key, and
    /// `PaneDuplicateOutcome.sameAgainKind` answers nil for exactly them.
    private func splitMenu(_ action: MenuBarAction, axis: SplitAxis, symbol: String) -> some View {
        MenuCommandGroup(action, symbol: symbol) {
            ForEach(PaneKind.allCases) { kind in
                splitRow(action, axis: axis, kind: kind)
            }
        }
        .disabled(model.shortcutModel == nil)
    }

    /// One kind, carrying the key when it is the kind this pane is already showing.
    ///
    /// The key is here rather than on the item the submenu hangs off because AppKit never sends
    /// the action of an item that has a submenu, so a key equivalent written on the parent is
    /// drawn beside a row that cannot fire. `TerminalPaneMenu` puts `Cmd+D` on its Terminal row
    /// for the same reason.
    @ViewBuilder
    private func splitRow(_ action: MenuBarAction, axis: SplitAxis, kind: PaneKind) -> some View {
        let row = Button(kind.title, systemImage: kind.symbol) {
            splitCentre(axis, opening: kind)
        }
        if kind == sameAgainKind, let key = MenuBarCatalogue[action].key {
            row.keyboardShortcut(key.equivalent, modifiers: key.eventModifiers)
        } else {
            row
        }
    }

    /// Which row of the two submenus carries the key, read on every rebuild of this body.
    /// `WorkspaceTabsStore` and `CenterTabStore` are both `@Observable`, so selecting another tab
    /// moves the key on its own, the way `zoom` greys itself above.
    private var sameAgainKind: PaneKind? {
        guard let workspace = model.shortcutModel else { return nil }
        let tabs = WorkspaceTabsStore.shared
        guard let tab = tabs.selectedTab(in: workspace) else { return nil }
        return PaneDuplicate.sameAgainKind(
            tabs.content(of: tabs.focusedPane(of: tab), in: tab), in: workspace
        )
    }

    /// The same call `CenterPaneView` makes for the same row of its own menu, so the two cannot
    /// end up splitting differently.
    private func splitCentre(_ axis: SplitAxis, opening kind: PaneKind) {
        guard let workspace = model.shortcutModel else { return }
        let tabs = WorkspaceTabsStore.shared
        guard let tab = tabs.selectedTab(in: workspace) else { return }
        let pane = tabs.focusedPane(of: tab)

        NewPane.open(kind, in: workspace) { content in
            tabs.split(tab: tab, pane: pane, axis: axis, showing: content)
        }
    }

    // MARK: - A terminal tab's own panes

    /// The tab the two terminal items act on: the shell tree in front, if what is in front is one.
    ///
    /// A shell tree is the only thing in the centre column that has panes of its own to zoom or to
    /// step focus around, which is why these two items are the terminal's rather than the column's.
    private var terminalOwnerID: String? {
        guard let workspace = model.shortcutModel else { return nil }
        let tabs = WorkspaceTabsStore.shared
        guard let tab = tabs.selectedTab(in: workspace),
              case .tool(let id) = tabs.content(of: tabs.focusedPane(of: tab), in: tab),
              CenterTabStore.shared.tabs(for: workspace.workspace.id)
                  .first(where: { $0.id == id })?.kind == .terminal else { return nil }
        return id
    }

    /// Greyed on a shell that has not been split, because there is nothing to zoom and nowhere to
    /// move focus to. `TerminalSplitStore` is `@Observable`, so splitting a shell ungreys both
    /// items without anything here asking again.
    private var canCommandTerminalPane: Bool {
        guard let ownerID = terminalOwnerID else { return false }
        return TerminalSplitStore.shared.panes(of: ownerID).count > 1
    }

    /// Straight to the store rather than through the terminal view, because the arrangement is the
    /// store's and neither of these two touches a shell. It is the same store `TerminalSplitView`
    /// calls when the keystroke arrives in a pane instead, so one command has one implementation.
    private func terminalPane(_ command: TerminalPaneCommand) {
        guard let ownerID = terminalOwnerID else { return }
        let splits = TerminalSplitStore.shared
        switch command {
        case .toggleZoom:
            _ = splits.toggleZoom(in: ownerID)
        case .focus(let direction):
            _ = splits.moveFocus(direction, in: ownerID)
        // Splitting and closing a shell pane are the tab's own, and the menu bar reaches neither
        // from here: Split Right opens in the CENTRE column and Close Pane closes a centre pane,
        // which are the two items directly above these in the same menu.
        // Adding a selection is the shell's own too, and the menu bar's Add to Chat finds
        // the shell through the responder chain rather than coming through here.
        case .split, .close, .addSelectionToChat:
            return
        }
    }

    /// Greyed on a strip with nothing to move to, rather than on no workspace at all, which is
    /// the same rule Split Right follows two items above.
    private var canCycleCentreTabs: Bool {
        guard let workspace = model.shortcutModel else { return false }
        return WorkspaceTabsStore.shared.entries(in: workspace).count > 1
    }

    /// Shared with Option+Tab. See `AppModel+TabCycle.swift`.
    private func cycleCentreTab(by offset: Int) {
        model.cycleCentreTab(by: offset)
    }

    /// Cmd+1 to Cmd+9, and the only place in the app a tab can be reached by name from the
    /// keyboard.
    ///
    /// Bloom bound neither these nor Ctrl+Tab: the full shortcut grep found 74 bindings and not one
    /// digit, so in a strip of five tabs the fifth was four presses of Cmd+Shift+]. Safari,
    /// Terminal and Xcode all bind them, and all give 9 to the last tab rather than to the ninth.
    ///
    /// A submenu that lists the tabs by their own names rather than nine items called Tab 1, which
    /// is how Terminal's Window menu draws the same keys, and it means the menu answers "what is
    /// open in this workspace" as well as carrying the shortcut. Which number reaches which tab is
    /// `TabCycle.numbered` in the core.
    @ViewBuilder
    private var goToTabMenu: some View {
        if let workspace = model.shortcutModel {
            let entries = WorkspaceTabsStore.shared.entries(in: workspace)
            MenuCommandGroup(.goToTab) {
                ForEach(TabCycle.numbered(entries), id: \.tab) { entry in
                    tabItem(entry.tab, ordinal: entry.ordinal, in: workspace)
                }
            }
            .disabled(entries.isEmpty)
        }
    }

    @ViewBuilder
    private func tabItem(_ tab: PaneContent, ordinal: Int?, in workspace: WorkspaceModel) -> some View {
        let button = Button(CenterTabStore.shared.title(of: tab, in: workspace)) {
            WorkspaceTabsStore.shared.select(tab, in: workspace)
        }
        if let ordinal {
            button.keyboardShortcut(KeyEquivalent(Character("\(ordinal)")), modifiers: .command)
        } else {
            button
        }
    }

    // MARK: - Closing what is in front

    /// What Cmd+W would close: the tab in front, or the pane of it the keyboard is in. See
    /// `TabClosure`, which is the rule and which the tests hold.
    private var closableTab: PaneContent? {
        guard let workspace = model.shortcutModel else { return nil }
        return closableTab(of: workspace)
    }

    /// What Rename Tab would open a field on: the tab in front, when it is one that has a name to
    /// change. The review and the notes are named after what they show, so a name written on
    /// either would be a label the next reopen throws away. See `TabRenaming` in the core, which is
    /// also what the tab's own menu asks.
    private var renamableTab: PaneContent? {
        guard let workspace = model.shortcutModel else { return nil }
        return renamableTab(of: workspace)
    }

    private func closableTab(of workspace: WorkspaceModel) -> PaneContent? {
        let tabs = WorkspaceTabsStore.shared
        guard let tab = tabs.selectedTab(in: workspace) else { return nil }
        return TabClosure.target(
            selectedTab: tab,
            focusedPaneContent: tabs.content(of: tabs.focusedPane(of: tab), in: tab)
        )
    }

    private func renamableTab(of workspace: WorkspaceModel) -> PaneContent? {
        guard let selected = WorkspaceTabsStore.shared.selectedTab(in: workspace) else { return nil }
        let kind = CenterTabStore.shared.tabs(for: workspace.workspace.id).first { $0.id == selected.id }?.kind
        return TabRenaming.canRename(selected, tabKind: kind) ? selected : nil
    }

    /// The field belongs to the strip, which owns the one that can be open at a time, so this asks
    /// rather than reaches. The same shape as the workspace rename above and for the same reason.
    private func renameSelectedTab() {
        guard renamableTab != nil else { return }
        NotificationCenter.default.post(name: .bloomRenameTab, object: nil)
    }

    private func closeSelectedTab() {
        guard let workspace = model.shortcutModel, let target = closableTab else { return }
        switch target {
        case .chat(let id):
            guard let session = workspace.sessions.first(where: { $0.id == id }) else { return }
            CloseSessionAlert.shared.close(session, in: workspace)
        case .tool(let id):
            guard let tab = CenterTabStore.shared.tabs(for: workspace.workspace.id)
                .first(where: { $0.id == id }) else { return }
            Task { await CenterTabStore.shared.close(tab, in: workspace) }
        }
    }

    // MARK: - Walking a review

    private var fileHistory: SourceHistory? {
        guard let workspace = model.shortcutModel,
              let tab = WorkspaceTabsStore.shared.selectedTab(in: workspace),
              case let .tool(id) = WorkspaceTabsStore.shared.content(
                of: WorkspaceTabsStore.shared.focusedPane(of: tab), in: tab),
              CenterTabStore.shared.tabs(for: workspace.workspace.id).contains(where: { $0.id == id && $0.kind == .review })
        else { return nil }
        return SourceNavigation.shared.histories[workspace.workspace.id]
    }

    /// Greyed when there is no review open or nothing changed in the worktree, which is the state
    /// the two hidden buttons expressed by not existing.
    private var canStepChangedFiles: Bool {
        guard let workspace = model.shortcutModel, !workspace.changedFiles.isEmpty else {
            return false
        }
        return CenterTabStore.shared.review(for: workspace.workspace.id) != nil
    }

    private func stepChangedFile(_ delta: Int) {
        guard let workspace = model.shortcutModel else { return }
        FileReview.step(delta, in: workspace)
    }

    private func closeCentrePane() {
        guard let workspace = model.shortcutModel else { return }
        let tabs = WorkspaceTabsStore.shared
        guard let tab = tabs.selectedTab(in: workspace) else { return }
        tabs.close(
            pane: tabs.focusedPane(of: tab), in: tab, of: workspace.workspace.id
        )
    }

    /// A terminal in a new tab, placed and selected exactly as the tab strip's own `+` does it.
    private func openPane(_ kind: PaneKind) {
        guard let workspace = model.shortcutModel else { return }
        NewPane.open(kind, in: workspace) {
            WorkspaceTabsStore.shared.select($0, in: workspace)
        }
    }

    /// A browser on the workspace's own dev server, which is what the `+` opens and what a split
    /// does not: this is the route that knows where that is. See `SessionTabsView.newBrowser`.
    private func openBrowserPane() {
        guard let workspace = model.shortcutModel else { return }
        Task {
            let address = await workspace.browserAddress()
            NewPane.open(.browser, in: workspace, url: address) {
                WorkspaceTabsStore.shared.select($0, in: workspace)
            }
        }
    }

    // MARK: - Finding

    /// Cmd+F. The pane in front gets first refusal, and the workspace search is what is left when
    /// nothing there can find. See `FindCommand`, which is the rule and holds the tests.
    private func find() {
        if !FindInPlace.isAvailable, let sourceFind {
            sourceFind.perform(.showFindInterface)
            return
        }
        switch FindCommand.find(
            canFindInPlace: FindInPlace.isAvailable, hasProjects: !model.repos.isEmpty
        ) {
        case .findInPlace:
            FindInPlace.perform(.showFindInterface)
        case .workspaceSearch:
            NotificationCenter.default.post(name: .bloomFocusSearch, object: nil)
        case nil:
            break
        }
    }

    private func step(_ action: NSTextFinder.Action) {
        if !FindInPlace.isAvailable, let sourceFind {
            sourceFind.perform(action)
            return
        }
        guard FindCommand.step(canFindInPlace: FindInPlace.isAvailable) == .findInPlace else {
            return
        }
        FindInPlace.perform(action)
    }

    // MARK: - What the Workspace menu is about

    /// The workspace the menu acts on, live or archived, decided by `WorkspaceMenuSubject`.
    private var subject: WorkspaceMenuSubject? {
        WorkspaceMenuSubject.resolve(selection: model.selection, focusedRow: focusedRow?.row)
    }

    /// The workspace an item may act on, or nil, which is the same answer the item's `disabled`
    /// reads. Asked twice per item on purpose: the action and the greying must not be able to
    /// disagree, and both are a dictionary lookup over values already in memory.
    private func workspace(for action: WorkspaceMenuAction) -> Workspace? {
        guard let subject, subject.allows(action) else { return nil }
        // The row a list published carries the workspace itself, which is the only way to reach an
        // ARCHIVED one: `AppModel` deliberately holds live workspaces alone, so an archived row
        // highlighted on Home is nowhere else in memory.
        if let focusedRow, focusedRow.workspace.id == subject.id { return focusedRow.workspace }
        return [model.selectedWorkspace, model.selectedArchivedWorkspace]
            .compactMap { $0 }
            .first { $0.id == subject.id }
    }

    /// A conversation has no workspace, so the sidebar selection names it directly and the
    /// workspace shortcut closes it, which archives it.
    private var selectedConversationID: SessionID? {
        if case .conversation(let id) = model.selection { id } else { nil }
    }

    /// Restore, which additionally has to say no while one is already running.
    private var restorableWorkspace: Workspace? {
        guard let workspace = workspace(for: .restore),
              !model.restoring.contains(workspace.id) else { return nil }
        return workspace
    }

    private var stoppableTranscript: TranscriptModel? {
        if let composerTranscript { return composerTranscript }
        return subjectModel?.activeTranscript
    }

    private var subjectModel: WorkspaceModel? {
        guard let id = subject?.liveID else { return nil }
        return model.existingModel(for: id)
    }

    /// Straight through to `AppModel.archive`, exactly as the sidebar's context menu and the
    /// window title's menu do.
    ///
    /// It used to raise an alert of its own first, which said only "The worktree will be removed."
    /// That is the one thing an archive always does, so it named nothing that was actually at
    /// stake, and it appeared on the routine archive as well, which is how a confirmation stops
    /// being read. `AppModel.archive` runs a git safety check and only stops when there is
    /// something specific to lose, and then it says what. Keeping both meant this shortcut alone
    /// asked twice on the dangerous archive and asked a useless question on the safe one.
    private func archive(_ workspace: Workspace) {
        Task { await model.archive(workspace) }
    }
}
