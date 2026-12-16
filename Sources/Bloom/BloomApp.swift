import SwiftUI
import BloomCore

struct BloomApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(BloomAppDelegate.self) private var appDelegate

    init() {
        #if DEBUG
        if WorkspaceLinkSnapshots.isRequested { WorkspaceLinkSnapshots.runAndExit() }
        if SourceEditorProbe.isRequested { SourceEditorProbe.runAndExit() }
        if AppChromeProbe.isRequested { AppChromeProbe.runAndExit() }
        if ComposerInputProbe.isRequested { ComposerInputProbe.runAndExit() }
        if InspectorVisibilityProbe.isRequested { InspectorVisibilityProbe.runAndExit() }
        if TranscriptSendProbe.isRequested { TranscriptSendProbe.runAndExit() }
        if TranscriptSelectionProbe.isRequested { TranscriptSelectionProbe.runAndExit() }
        if MarkdownTableProbe.isRequested { MarkdownTableProbe.runAndExit() }
        if NumericTextProbe.isRequested { NumericTextProbe.runAndExit() }
        #endif
        if BrowserViewportDemo.isRequested { BrowserViewportDemo.schedule() }
        // First, before anything else in the process. Every `@AppStorage` binding in the app
        // resolves its key the moment the view holding it is created, and a binding that has
        // already answered from an empty domain would then WRITE that empty answer back, which
        // is how a migration that runs one step too late destroys the thing it came to save.
        LegacyDefaults.migrate()
        CrashReportingService.shared.start()

        // The stored appearance, applied while the process is still faceless. It used to be a
        // side effect of `SettingsView.init`, which made a dark preference's arrival at launch
        // depend on SwiftUI choosing to construct the Settings scene's content eagerly, an
        // implementation detail that owed nothing to the first window drawn.
        AppearancePreference.apply(UserDefaults.standard.string(forKey: "appearance") ?? "system")

        // A development affordance: `Bloom --snapshot <dir>` draws the interface straight to PNG
        // and exits, so it can be looked at without a screen recording permission. It has to run
        // before any scene exists, which is why it lives in the initialiser.
        if Snapshot.isRequested { Snapshot.runAndExit() }
        if Snapshot.isWindowCaptureRequested { Snapshot.scheduleWindowCapture() }
        if Snapshot.isGalleryCaptureRequested { Snapshot.scheduleGalleryCapture() }
        Snapshot.scheduleURLIfRequested()
        Snapshot.scheduleRunningStateIfRequested()
        Snapshot.scheduleSetupLogExpansionIfRequested()
        Snapshot.scheduleNoticeIfRequested()
        Snapshot.scheduleTerminalWorkspaceIfRequested()

        // A development affordance too: `Bloom --frame-probe <out.json>` drags the sidebar divider
        // and records how long each frame actually took. See `FrameProbe`.
        if FrameProbe.isRequested { FrameProbe.schedule() }

        // And another: `Bloom --switch-probe <out.json>` times the path from clicking a workspace
        // to seeing it. See `SwitchProbe`.
        if SwitchProbe.isRequested { SwitchProbe.schedule() }

        // And its sibling one level in: `Bloom --tab-probe <out.json>` times the path from picking
        // a tab in the centre column to seeing it. See `TabProbe`.
        if TabProbe.isRequested { TabProbe.schedule() }

        // And the one that answers "the chat does not scroll smoothly": `Bloom --scroll-probe
        // <out.json>` walks a long transcript top to bottom and records what each frame cost.
        // See `ScrollProbe`.
        if ScrollProbe.isRequested { ScrollProbe.schedule() }

        // And the one that answers "resizing is not smooth when there is a chat, a browser and a
        // change list on screen at once": `Bloom --resize-probe <out.json>` puts all three up and
        // then drags the window's own edge. `FrameProbe --probe-gesture window` measures the same
        // gesture with whatever happened to be showing; this one measures the arrangement the
        // complaint is about. See `ResizeProbe`.
        if ResizeProbe.isRequested { ResizeProbe.schedule() }

        // And the one that measures the app being USED rather than a gesture somebody made to it:
        // `Bloom --stream-probe <out.json>` types into the composer and then streams a turn into
        // the transcript, and reports what each keystroke and each delta cost the window. See
        // `StreamProbe`.
        if StreamProbe.isRequested { StreamProbe.schedule() }

        // And the one that asks whether a gesture DID WHAT IT SAID rather than what it cost:
        // `Bloom --jump-probe <out.json>` asks for the live end from several starting positions
        // and reports how far short of it the view came to rest. See `JumpProbe`.
        if JumpProbe.isRequested { JumpProbe.schedule() }

        // And the one that catches a bug rather than timing a gesture: `Bloom --composer-probe
        // <out.json>` drags the composer's divider and reports, row by row, what the height cache
        // and the table each believe before it, after it, after a scroll and after a window
        // resize. It is how somebody finally watches the transcript go blank. See `ComposerProbe`.
        if ComposerProbe.isRequested { ComposerProbe.schedule() }
        if TranscriptLayoutProbe.isRequested { TranscriptLayoutProbe.schedule() }
        if TranscriptAppendProbe.isRequested { TranscriptAppendProbe.schedule() }
        if CommentFocusProbe.isRequested { CommentFocusProbe.schedule() }
        if QuestionFocusProbe.isRequested { QuestionFocusProbe.schedule() }
        if MessageArrivalProbe.isRequested { MessageArrivalProbe.schedule() }
        if ArchiveFailureProbe.isRequested { ArchiveFailureProbe.schedule() }
        if StreamingRenderingProbe.isRequested { StreamingRenderingProbe.schedule() }
        if MergeContrastProbe.isRequested { MergeContrastProbe.schedule() }
        if WelcomeRestartProbe.isRequested { WelcomeRestartProbe.schedule() }

        // And the one that answers "the battery menu says Bloom is using significant energy":
        // `Bloom --idle-probe <out.json> --idle-worktrees <list>` runs the diff stat pass the six
        // second loop runs and reports what it cost in process time and in subprocesses. It is the
        // only one of the family that measures the case where nothing is happening. See `IdleProbe`.
        if IdleProbe.isRequested { IdleProbe.schedule() }

        // **Not a probe, and it ships.** `kill -USR1` on this process writes everything the
        // transcript believes about itself to a file in the temporary directory, so a pane that is
        // wrong can be read while it is wrong rather than reasoned about afterwards. The blank
        // transcript has been fixed three times from readings taken by a probe launched
        // afterwards, and not once from the app it happened in. See `TranscriptStateDump`, which
        // carries what the file says and why the order of the two lines inside `listen` matters.
        TranscriptStateDump.listen()

        // And two last ones. `Bloom --menu-probe <out.png>` opens one of the centre pane's split
        // submenus and photographs it, which nothing else can; `Bloom --menu-action <title>`
        // performs a real item of a real menu and reports the windows either side of it, which is
        // the only way to answer "clicking that did nothing". Debug builds only. See `MenuProbe`
        // and `MenuActionProbe`.
        #if DEBUG
        if MenuProbe.isRequested { MenuProbe.schedule() }
        if MenuActionProbe.isRequested { MenuActionProbe.schedule() }
        // `Bloom --teardown-probe <out.json>` leaves Home while the window is in live resize,
        // which is the AttributeGraph abort `HomePresence` exists to stop. See `TeardownProbe`.
        if TeardownProbe.isRequested { TeardownProbe.schedule() }
        if HostDepthProbe.isRequested { HostDepthProbe.schedule() }
        if ComposerHostProbe.isRequested { ComposerHostProbe.schedule() }
        #endif
        Log.launchStep("app initialised")
    }

    /// The thicknesses the window's minimum width is built out of.
    ///
    /// Derived rather than a literal, and conditional rather than derived once. The minimum used to
    /// be a flat 1000, which was chosen before the centre column and the inspector became an
    /// `NSSplitViewController` with real minimum thicknesses. Those minimums do not negotiate: at
    /// 1000 the split view needed 121 points more than it was given and simply overflowed, so a
    /// window dragged to its own minimum clipped the sidebar's rows off their leading edge and the
    /// inspector's Create Pull Request button off the trailing one.
    ///
    /// It then became 1122, which is those panes added up with the sidebar at its maximum, and 1122
    /// is what a window showing two panes was still being held to. `WindowWidths` is where that
    /// stopped being a constant: it carries the numbers below, answers the minimum for the state
    /// the window is actually in, and owns the companion rule that makes a conditional minimum safe
    /// rather than a trap. Read its head before changing any of these five numbers.
    static let widths = WindowWidths(
        sidebar: Self.sidebarMaximumWidth,
        sidebarMinimum: Self.sidebarMinimumWidth,
        detail: DetailSplitViewController.detailMinimum,
        inspector: DetailSplitViewController.inspectorMinimum,
        // AppKit's `.thin` divider, which is one point. Both boundaries in this window use it.
        divider: 1
    )

    /// The main window's scene id. Named rather than repeated, because the project window brings
    /// it forward before asking this window to present New Workspace.
    static let mainWindowID = "main"

    /// What the sidebar column may be dragged out to. Shared with `RootView`, which declares it on
    /// the column, so the window minimum above can never fall out of step with it.
    ///
    /// This is also what the window RESERVES for that column, rather than the width it is at, and
    /// the obvious next saving is to reserve the real width instead. Read why that is not taken in
    /// `WindowWidths` before reaching for it: it is worth up to 220 points and it puts a minimum
    /// that rises under a window that will not grow behind a control the owner drags constantly.
    static let sidebarMaximumWidth: CGFloat = 420

    /// And what it may be squeezed to, which is the same arrangement: declared on the column in
    /// `RootView`, and the number `WindowWidths` folds the column away below.
    static let sidebarMinimumWidth: CGFloat = 200

    var body: some Scene {
        // A single `Window` rather than a `WindowGroup`. Bloom's whole model is one window
        // listing every workspace, and a WindowGroup opens an extra window every time a
        // `bloom://` link arrives, which is the opposite of what a deep link should do.
        Window("Bloom", id: Self.mainWindowID) {
            RootView()
                .environment(model)
                // Conditional, because the window does not need room for a pane that is not on
                // screen. It goes back up when the inspector is presented, and `WindowWidths`
                // explains why raising it is not enough on its own: see
                // `DetailSplitViewController.makeRoomForInspector`, which is the other half.
                .frame(
                    minWidth: Self.widths.minimum(withInspector: model.isInspectorPresented),
                    minHeight: 620
                )
                .handlesBloomURLs(using: model)
                // What the rest of the OS is told: the App Nap assertion and the dock badge,
                // the worktree behind the title bar, and the optional menu bar item. All three
                // follow the same state, and none of it is any feature view's business.
                .reportsAgentActivity(model)
                // The window's one heartbeat, for as long as an agent is working and the window
                // is the front one. Here rather than in either of the views that move, because
                // there are two of them and they have to be on the same clock. See `BusyPulse`.
                .runsBusyPulse(model)
                .showsWorkspaceInTitleBar(model)
                .showsAgentsInMenuBar(model)
                // The title bar is painted in Bloom's chrome rather than in the system's window
                // material, so the strip across the top belongs to the same window as everything
                // under it. See `WindowChrome`.
                .paintsTitleBar(model)
                // The delegate needs the state to shut it down on quit, and this is the first
                // moment both exist. Handing it over explicitly keeps the app free of a global.
                .onAppear { appDelegate.attach(model) }
        }
        // A normal titled window, not `.hiddenTitleBar`. Hiding the title bar was what left the
        // traffic lights floating on a bare strip with the sidebar starting underneath them. A
        // unified toolbar puts them back where AppKit expects, on the same row as the toolbar,
        // and the split view gets its sidebar toggle for free.
        //
        // The title is shown, where it used to be hidden because the toolbar named the workspace
        // itself. A hidden title also hides the proxy icon, and with it the two things every
        // document window on the Mac can do: drag the folder out of the title bar, and
        // Command-click the title for the path above it. Bloom's workspaces are folders, so that
        // is worth more than a second copy of the name. The chip that used to sit beside it gave
        // the name up in return, then the project, then its last three items to the workspace's
        // own row in the sidebar, and the title bar is the window's again. See `TitleBarStrip`.
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1_440, height: 900)
        .commands {
            // One `Commands` body, and it is on the MAIN window: SwiftUI only realizes a scene's
            // commands while one of that scene's own windows is key, so the item that opens the
            // project settings window cannot live on that window's own scene or it would appear
            // only once the window was already open. It is a row of `BloomCommands`' File group
            // now, which is where `MenuBarCatalogue` says it is.
            BloomCommands(model: model)
        }

        Settings {
            SettingsView()
                .environment(model)
                // Cmd+W, which every window in the app lost when the standard Close was re-keyed.
                // Not Escape: this window is full of fields, and Escape in a field reverts the
                // edit. See `WindowRoles`.
                .windowRole(.utility)
        }
        .defaultSize(width: 850, height: 700)

        // One window per project, opened from the gear on its sidebar header. See the scene.
        RepoSettingsWindow(model: model)

        // Where a project is started, a window for the same reason and at the owner's asking. One
        // of these rather than one per project: it is not about a project yet. See the scene.
        StartProjectWindow(model: model)

        // The map of the seas workspaces have been named after, opened from the Window menu.
        // See the scene.
        OceansWindow(model: model)
    }
}
