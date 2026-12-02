import SwiftUI
import BloomCore

/// Everything you can do to a workspace, as the right click menu on its row, and the shorter one
/// on the window's title.
///
/// One copy, used by the sidebar (`SidebarWorkspaceRow`) and by Home (`HomeRowMenu`). It was two,
/// deliberately and temporarily, with a note in `HomeRowMenu` saying what to pull out when the two
/// were put back together, and this is that: a view taking the workspace and one `onRename`
/// closure, reading `AppModel` from the environment as both sites already did. The rename is the
/// only thing the two callers genuinely do differently, because the sidebar writes an id into a
/// binding shared across its whole list and Home writes one into its own.
///
/// The duplication was tolerable while the menu was six items that never changed. It stopped being
/// tolerable the moment two items were added to it: the same workspace would have answered
/// differently depending on which list you happened to right click in, which is exactly the drift
/// that put `WorkspaceNameText` in this folder.
///
/// Archived workspaces are not drawn from here. The sidebar never lists one, and Home's menu for
/// one is a different, shorter menu about a worktree that no longer exists, so it stays where it
/// is, in `HomeRowMenu`, next to the reasoning for it.
///
/// ## Four groups, and the rule is what each one acts on
///
/// The first group is about the ROW and changes nothing outside Bloom: what it is called, whether
/// it floats, whether it is shouting at you, what colour it is. The unread mark leads, because the
/// owner reaches for it most, straight after a turn finishes; Rename follows, which it used to
/// lead, having once sat fourth under a submenu where it was hunted for.
/// The second is about the CHECKOUT ON DISK: it opens the worktree, in the editor and in anything
/// else that can take it, shows it, puts its branch on the clipboard, and runs the repository's
/// setup script in it. The third is the PROJECT the workspace belongs to, and it is a group of one
/// because nothing else in this menu acts on anything that wide. The last destroys the workspace,
/// behind a rule of its own.
///
/// Project Settings is here because the row lost its hover menu. The row's archive button is the
/// only control left under the pointer, so the right click is where everything else lives, and
/// the owner went looking for the project's settings there. It opens the project this row is in,
/// not the selected workspace's, which is why it is a plain button rather than `MenuCommand`: that
/// would show File's Shift Command comma beside it, a shortcut that acts on a different project
/// whenever the row right clicked is not the selected one.
///
/// Running setup is the only one of the four that CHANGES the checkout rather than looking at it,
/// so it sits at the foot of its group rather than at the top next to Open in Editor, where a slip
/// of the pointer would start a `composer install`. It is not in the row group, which is for the
/// things that change nothing outside Bloom, and it is not down beside Archive, which is a group
/// of one on purpose.
///
/// Ask Siri, which the owner sees at the top of this menu, is not in this list and is not ours to
/// move. macOS 27 puts it on context menus itself for a user who has Apple Intelligence on. The
/// menu was read back as AppKit built it and carried these items and nothing else, so nothing here
/// contributes it, and there is no switch to reach it with: `NSMenu.allowsContextMenuPlugIns`
/// covers Services and contextual menu plug-ins, Ask Siri is registered as neither, and a SwiftUI
/// `contextMenu` hands out no `NSMenu` to set it on in any case.
///
/// ## Why the colour is a submenu of named rows and not Finder's row of swatches
///
/// Finder draws seven bare coloured dots on one line, and that shape is not reachable from here.
/// It is not a matter of taste and it was not assumed. Five variants were built and the `NSMenu`
/// SwiftUI produced for each was read back item by item:
///
///   - An `HStack` of swatch buttons is FLATTENED. The seven buttons become seven separate menu
///     items, each with an empty title, no image and no `view`, which is a menu with a column of
///     blank rows in the middle of it. SwiftUI never sets `NSMenuItem.view` for anything, in any
///     variant, so the custom view item Finder itself uses has no route in from a SwiftUI menu.
///   - A SwiftUI `Circle` in a `Label`'s icon position keeps the title but draws no image at all.
///     This is the neighbouring rule `RepoIconImage` already paid to learn.
///   - `Label { Text(name) } icon: { Image(nsImage:) }` comes through whole: title and a 12 point
///     image, in the two slots a menu item has for them.
///   - A `Menu` wrapping an inline `Picker` gets the tick, and a separator above and below the
///     group that nothing asked for.
///   - A bare `Picker` in the menu makes its own submenu, with the tick on the current row, the
///     images intact and no stray rules. That is the one below.
///
/// So the tick is the platform's, drawn in the state column beside the swatch rather than instead
/// of it, and "None" is a row like any other rather than a second gesture to learn.
///
/// ## The title's menu is the same items, cut down, in the same file
///
/// `WindowTitleControl` right clicks onto `.title`, which is Rename, Copy Name, Copy Branch Name,
/// then Open in Editor and Reveal in Finder. Four of those five are the row's own leaves, reached
/// through the same properties, so an edit to one is an edit to both; only Copy Name is new, and
/// it is here because the title is the one place in the window where the name is the thing you are
/// pointing at.
///
/// **Those three used to BE the title bar's menu**, in the chip `TitleBarStrip` describes, and
/// they came off it because a row a few centimetres away already carried them. On the name itself
/// that argument does not hold: this is the workspace, not a row about it.
///
/// What is left out, and why. Pin, Unread and Colour are about the ROW in a list, and there is no
/// row here. Run Setup needs a live `WorkspaceModel` and is the one item that changes the checkout.
/// Archive is destructive, and the window's title is the worst place in the app to put a
/// destructive item: it is the one thing you double click on purpose. All of them keep their
/// places on the row and in the Workspace menu, with their shortcuts.
struct WorkspaceMenuItems: View {
    /// Which of the two menus this is.
    enum Scope {
        /// A workspace's row, in the sidebar or on Home: everything.
        case row
        /// The window's title: the name, the branch, and the checkout.
        case title
    }

    var workspace: Workspace
    var scope: Scope = .row
    /// A visible source can keep the safety question attached to its own control.
    var onArchive: (() -> Void)?
    /// Raised to the list, which owns the one rename field that can be open at a time.
    var onRename: (WorkspaceID) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        switch scope {
        case .row: rowItems
        case .title: titleItems
        }
    }

    @ViewBuilder
    private var rowItems: some View {
        WorkspaceUnreadItem(workspace: workspace, app: app)
        renameItem
        WorkspacePinItem(workspace: workspace, app: app)
        WorkspaceOnHoldItem(workspace: workspace, app: app)
        WorkspaceColourItem(workspace: workspace, app: app)
        Divider()
        openInEditorItem
        openWorktreeInItem
        revealInFinderItem
        openInDefaultBrowserItem
        copyBranchItem
        setupItem
        Divider()
        projectSettingsItem
        Divider()
        // Straight through, with no dialog of its own. Whether this needs confirming is not
        // something a menu can know: it depends on what is uncommitted, what is running and what
        // GitHub says about the branch, and `AppModel.archive` is where all three come together.
        // Asking here as well meant a sheet on every archive, including the routine one, which is
        // exactly how a confirmation stops being read.
        //
        // The sidebar row's own hover archive button DOES ask every time, and that is not a
        // disagreement with this. See `SidebarWorkspaceRow.confirmRowArchive`.
        Button("Archive", role: .destructive) {
            if let onArchive {
                onArchive()
            } else {
                Task { await app.archive(workspace) }
            }
        }
    }

    /// Rename leads, because renaming is what the menu on a name is for.
    @ViewBuilder
    private var titleItems: some View {
        renameItem
        copyNameItem
        copyBranchItem
        Divider()
        openInEditorItem
        revealInFinderItem
    }

    // MARK: - The leaves both menus share

    private var renameItem: some View {
        Button("Rename") { onRename(workspace.id) }
    }

    private var openInEditorItem: some View {
        Button("Open in Editor") { Reveal.inEditor(workspace.path, repo: workspace.repoID) }
    }

    /// Everything else that can open this worktree, under the item that opens it in the editor.
    ///
    /// **It was reachable from one place in the app, and that place was an overflow button in the
    /// inspector's toolbar.** Settings promises that an application you add "joins every Open in
    /// menu, including Open Worktree in", and a user who added iTerm and PHPStorm wrote in to say
    /// he could not find that menu anywhere, having looked where anybody would look: the right
    /// click menu on the workspace. He was right. `Open in Editor` above goes through
    /// `Reveal.inEditor`, which asks for the preferred editor and never offers a terminal, a git
    /// client or anything else the user added, so on this menu there was no route to them at all.
    ///
    /// Both, rather than the submenu replacing the item. `OpenInMenu` explains why the parent row
    /// of a submenu cannot carry an action of its own: AppKit never delivers it. Opening the
    /// worktree in the editor you always use is the common case and it stays one click.
    ///
    /// The repository is put in the environment here because the sidebar has none to inherit. It
    /// is what makes the submenu remember a choice per project rather than globally, which is the
    /// whole point of `EnvironmentValues.openInRepoID`.
    private var openWorktreeInItem: some View {
        OpenInMenu(target: .folder(workspace.path), noun: "Worktree")
            .environment(\.openInRepoID, workspace.repoID)
    }

    private var revealInFinderItem: some View {
        Button("Reveal in Finder") { Reveal.inFinder(workspace.path) }
    }

    /// The workspace's own address, the one the tab strip's `+` opens a Bloom browser on, handed to
    /// whatever the Mac says opens web pages.
    ///
    /// Greyed rather than absent, so the items under it do not move between one row and the next.
    /// Whether to grey it is `WorkspaceBrowserURL.mayResolve`, which is a guess from the port and
    /// the settings a live model has already read, because the real answer is async and can
    /// allocate a port. The press asks for the real answer, and `BrowserAddress.external` has the
    /// last word on whether it may leave Bloom. A press in the gap between the two does nothing.
    private var openInDefaultBrowserItem: some View {
        let stated = app.existingModel(for: workspace.id)?.settings.browserURL
        return Button(BrowserToolbar().openInDefaultBrowser.name) {
            let model = app.model(for: workspace)
            Task {
                let address = await model.browserAddress()
                if let url = BrowserAddress.external(from: address) { NSWorkspace.shared.open(url) }
            }
        }
        .disabled(!WorkspaceBrowserURL.mayResolve(port: workspace.port, stated: stated))
    }

    /// The project's settings window, for the project this workspace is in. See the type's note
    /// on why it is not `MenuCommand`.
    private var projectSettingsItem: some View {
        Button(MenuBarCatalogue[.projectSettings].title) {
            openWindow(id: RepoSettingsWindow.id, value: workspace.repoID)
        }
    }

    private var copyBranchItem: some View {
        Button("Copy Branch Name") { Clipboard.copy(workspace.branch) }
    }

    /// The title's alone. A row shows the name it is about; the title IS the name.
    private var copyNameItem: some View {
        Button("Copy Name") { Clipboard.copy(workspace.name) }
    }

    /// Running this repository's setup script in this worktree, worded and gated by
    /// `SetupRunOffer`, which is also what the menu bar's Workspace menu draws. Absent when the
    /// repository has no setup script, greyed while a run is going, and "Run Setup" rather than
    /// "Run Setup Again" on a workspace where it has never run. It asks before it runs, through
    /// the same `SetupRunAlert` the other two controls go through.
    ///
    /// **Nothing is offered for a workspace with no live `WorkspaceModel`, and that is not a
    /// no-op waiting to happen.** Two of the three facts the item is made of are the model's:
    /// whether the repository has a setup script is what its last read of the settings file said,
    /// and a settings file is read off disk, asynchronously, per model. A workspace that has not
    /// been selected in this launch has never had one made, so the menu would be guessing at both
    /// the title and whether to draw the row at all.
    ///
    /// It cannot make one to ask, either. `AppModel.model(for:)` writes, and calling it from a
    /// view body crashed the app once, which is why `existingModel(for:)` exists and is what this
    /// reads. Making one in the press instead would be worse than absent: a brand new model's
    /// settings are empty until its first read lands, so `runSetupAgain`'s own guard would refuse
    /// the run that was just asked for and say nothing about it.
    ///
    /// So it is the rule the transcript's failed setup link already follows, for the same reason.
    /// See `WorkspaceEventsView.showsRunSetupAgain`. What would remove the gap is the repository's
    /// settings being cached per project rather than per workspace model, which is a change with
    /// its own invalidation question and is not this one.
    @ViewBuilder
    private var setupItem: some View {
        if let model = app.existingModel(for: workspace.id), let offer = model.setupRunOffer {
            Button(offer.title) { SetupRunAlert.shared.ask(model) }
                .disabled(!offer.isEnabled)
        }
    }

}

// MARK: - The three that are about the row, and are now in two menus

/// Pin, as a menu item.
///
/// Its own view rather than a property on `WorkspaceMenuItems`, because the Workspace menu at the
/// top of the screen offers the same item and a `Commands` body is not in the environment this
/// file reads `AppModel` from. Handing the model in is what lets one implementation serve both, so
/// a workspace cannot be offered Pin on its row and Unpin in the menu bar.
///
/// One item that changes its label rather than two, which is the shape all three of these have.
struct WorkspacePinItem: View {
    var workspace: Workspace
    var app: AppModel

    var body: some View {
        MenuCommand(.pin, alternate: workspace.pinned) {
            Task { await app.togglePinned(workspace) }
        }
    }
}

/// The on hold mark, as a menu item. See `WorkspaceOnHoldMark` for when it is offered and pressable.
struct WorkspaceOnHoldItem: View {
    var workspace: Workspace
    var app: AppModel

    var body: some View {
        if let mark = WorkspaceOnHoldMark.action(for: workspace) {
            let turnIsOpen = app.isRunning(workspace) || app.isAwaitingPermission(workspace)
            MenuCommand(.onHold, alternate: mark == .takeOffHold) {
                Task { await app.setOnHold(workspace, mark.onHold) }
            }
            .disabled(!WorkspaceOnHoldMark.isEnabled(mark, turnIsOpen: turnIsOpen))
        }
    }
}

/// The on hold mark of a project-free conversation, drawn by its row's menu and by the menu bar,
/// so both carry the same label and the same `⇧⌘O`.
struct ConversationOnHoldItem: View {
    var id: SessionID
    var app: AppModel

    var body: some View {
        let mark: OnHoldMarkAction = app.ask.conversationsOnHold.contains(id) ? .takeOffHold : .putOnHold
        let turnIsOpen = app.ask.isRunning(id) || app.ask.transcript(for: id)?.isAwaitingPermission == true
        MenuCommand(.onHold, alternate: mark == .takeOffHold) {
            Task { await app.ask.setOnHold(id, mark.onHold) }
        }
        .disabled(!WorkspaceOnHoldMark.isEnabled(mark, turnIsOpen: turnIsOpen))
    }
}

/// The unread mark, as a menu item.
///
/// Which of the two labels it wears is decided in the core, so the sidebar, Home and the menu bar
/// cannot disagree about one workspace. See `WorkspaceUnreadMark`, which is also where the
/// archived case is argued out: an archived row's `unread` is a flag nothing draws.
///
/// Absent rather than greyed on a row that has no answer, which is what a context menu does. The
/// menu bar's copy greys instead, because a menu bar is a map of what the app can do; that greying
/// is `WorkspaceMenuSubject.allows` and happens before this view is built at all.
struct WorkspaceUnreadItem: View {
    var workspace: Workspace
    var app: AppModel

    var body: some View {
        if let mark = WorkspaceUnreadMark.action(for: workspace) {
            MenuCommand(.unreadMark, alternate: mark == .markRead) {
                Task { await app.setUnread(workspace, mark.unread) }
            }
        }
    }
}

/// The colour submenu: None, then the ten colours, with the tick on the current one.
///
/// A bare `Picker`, which is what makes its own submenu titled "Colour" with the state column
/// filled in for us. A `Button` carrying a checkmark symbol in its label never gets one, which
/// is the same thing `ComposerOptionMenu` found.
///
/// None is offered as its own row rather than by pressing the current colour again, which is
/// how Finder clears a tag. A press that means "set" everywhere except on one row, where it
/// means "clear", is a rule you can only find out about by losing a colour you wanted.
struct WorkspaceColourItem: View {
    var workspace: Workspace
    var app: AppModel

    var body: some View {
        // The picker's own label, which is what it draws as the submenu's title. It comes from the
        // table so the row menu and the menu bar cannot spell it two ways.
        Picker(MenuBarCatalogue[.colour].title, selection: selection) {
            Text("None").tag("")
            ForEach(WorkspaceColour.all) { colour in
                Label {
                    Text(colour.name)
                } icon: {
                    if let swatch = WorkspaceColourImage.of(colour.hex) {
                        // `.original`, or the swatch is repainted flat in the label's colour and
                        // the menu comes up as ten grey dots.
                        Image(nsImage: swatch).renderingMode(.original)
                    }
                }
                .tag(colour.hex)
            }
        }
    }

    /// The empty string is "no colour", because a `Picker` needs every row to carry a tag of one
    /// type and there is no row to put `nil` on.
    ///
    /// A workspace holding a hex that is not in the list selects nothing, so no row is ticked and
    /// the dot on the row goes on being drawn in the colour it was given. That is the right way
    /// round: the stored value is the truth and this list is only the menu's opinion of it.
    private var selection: Binding<String> {
        Binding(
            get: { workspace.colour ?? "" },
            set: { hex in
                Task { await app.setColour(workspace, to: hex.isEmpty ? nil : hex) }
            }
        )
    }
}
