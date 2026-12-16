import AppKit
import SwiftUI
import BloomCore

/// Names the window after the workspace the user is looking at.
///
/// **It used to set a `representedURL` as well, and that is deliberately gone.** A represented URL
/// makes a title bar behave like a document window's: the folder can be dragged out of it, and
/// Command-clicking the title drops down the path from the worktree up to the volume. Bloom's
/// workspaces really are folders, so the affordance was free.
///
/// What it also does is draw a folder proxy icon in front of the title, and macOS reveals that
/// icon on hover. The owner asked for it to go: a chat window that grows a folder badge when the
/// pointer crosses its title reads as a document window, and this is not one. The icon is not
/// separable from the URL, so hiding the button would be fighting AppKit for a picture it will
/// put back; the URL goes instead, and the drag and the path menu go with it. If either is ever
/// wanted again it is one line here.
///
/// On Home there is no workspace, so the title says Bloom rather than staying on the last one.
///
/// **AppKit no longer DRAWS the title.** `WindowTitleControl` does, as a toolbar item, so that a
/// double click can be bounded to the run of text rather than to the whole bar: a double click
/// anywhere in a title bar is already the system's, wired to Zoom or Minimise in Desktop & Dock.
/// The window still has a title, which is what the Window menu, Mission Control, the Dock and
/// saved window state read, and it names the project too: see `WindowTitleParts`. What this file keeps is the title itself; `WindowChrome` is what turns
/// AppKit's drawing of it off.
struct WindowTitle: ViewModifier {
    let app: AppModel

    @State private var hostWindow = WeakWindow()

    private var title: WindowTitleParts {
        if app.selection == .mail { return WindowTitleParts(name: "Incoming mails") }
        if let workspace = app.selectedWorkspace {
            return WindowTitleParts(
                name: workspace.name,
                project: app.repo(for: workspace)?.name,
                folder: workspace.path
            )
        }
        if case .conversation(let id) = app.selection,
           let conversation = app.ask.sessions.first(where: { $0.id == id }) {
            return WindowTitleParts(name: app.ask.title(for: conversation))
        }
        return WindowTitleParts(name: "Bloom")
    }

    func body(content: Content) -> some View {
        content
            .background(WindowAccessor(window: $hostWindow))
            // Two triggers, because either half can arrive first: the window is attached one pass
            // after the view exists, and the selection changes for the rest of the launch.
            .onChange(of: title, initial: true) { _, value in apply(value) }
            .onChange(of: hostWindow, initial: true) { _, _ in apply(title) }
    }

    private func apply(_ title: WindowTitleParts) {
        guard let window = hostWindow.window else { return }
        let value = title.full
        window.title = value
        // Cleared rather than merely never set. A window restored from a previous launch, or one
        // that carried a represented URL before this was changed, keeps it otherwise, and the
        // folder icon would come back for exactly the readers who had already seen it.
        window.representedURL = nil
        // The worktree, to Accessibility alone: a time tracker files by path, and unlike a
        // represented URL this draws no folder icon.
        window.setAccessibilityDocument(title.documentURL)
        // SwiftUI later puts the scene's name back in `window.title`, and Timing then read "Bloom"
        // alone. An explicit accessibility title outlives that.
        window.setAccessibilityTitle(window.title)
        // Read BACK rather than passed on, so a build's own mark comes with it. See
        // `WindowTitleText`. Whether AppKit draws any of this is `WindowChrome`'s to say.
        WindowTitleText.shared.set(title.drawn(from: window.title))
    }
}

/// What the title bar reads, published so a view can draw it.
///
/// It is `window.title` read back, less the project, rather than the name that went in, and that is the only reason
/// this exists. `Tools/dev-build.sh` patches the assignment in `WindowTitle.apply` to prefix
/// "[DEV] ", so once AppKit stops drawing the title a dev window has to keep saying so; reading
/// the window back picks that mark up without a second anchor to keep in step with the first.
///
/// **The name being EDITED never comes from here.** `WindowTitleControl` seeds its field from the
/// workspace, so no build prefix can reach a stored name.
@MainActor
@Observable
final class WindowTitleText {
    static let shared = WindowTitleText()

    private(set) var text = "Bloom"

    /// The selection whose title tells VoiceOver it is running, because what it shows has a turn
    /// under way and no tab strip to say so in. See `BusySignalPlacement`.
    ///
    /// The column draws that turn as a segment along its top edge, which is decoration and hidden
    /// from VoiceOver. A tab says "Running" as its own value; with no tab, the title is the name of
    /// the one there is, so it says it instead. That is the only reader of this now: the title's
    /// ink is plain.
    ///
    /// Here because the column that knows is not the view that draws the title: `WindowTitleControl`
    /// is a toolbar item, and the answer depends on whether the column's strip is up, which only
    /// the column can say (a tab being renamed draws the strip for one tab).
    ///
    /// A selection rather than a flag, because the view that sets it and the view that clears it
    /// are not always one view in one order. Switching workspace can bring the next column up
    /// before the last one has gone, and a flag would let the last one clear what the next one had
    /// just set.
    private(set) var busySelection: SidebarSelection?

    private init() {}

    func set(_ value: String) {
        guard text != value else { return }
        text = value
    }

    /// Says whether a selection's title reads as running. Clearing only clears that selection's own
    /// claim.
    func setBusy(_ isBusy: Bool, for selection: SidebarSelection) {
        if isBusy {
            guard busySelection != selection else { return }
            busySelection = selection
        } else if busySelection == selection {
            busySelection = nil
        }
    }
}

extension View {
    func showsWorkspaceInTitleBar(_ app: AppModel) -> some View {
        modifier(WindowTitle(app: app))
    }
}
