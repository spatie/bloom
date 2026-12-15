import SwiftUI
import BloomCore

/// One workspace in the sidebar.
///
/// This exists as its own type because the leading glyph carries more weight than anything else
/// in the window: with a dozen agents running in parallel, the glyph is the only thing that says,
/// without a click, which of them is working, which needs reading and which fell over. Everything
/// else on the row is secondary and is allowed to truncate.
///
/// What the mark distinguishes is decided by `WorkspaceStatus`, not here, and how it is drawn by
/// `WorkspaceStatusGlyph`, which conversation rows also use. The
/// verdict spans both halves of a workspace's life, the local one (setting up, running, unread,
/// changed) and GitHub's (draft, checks, merged), because a column that shows only the local half
/// cannot answer the question the user actually has, which is which of these is finished.
///
/// The row is a `Label`, not an `HStack` with a glyph in front of the name. That is what keeps the
/// mark and the name on the icon and text columns the list itself defines, so the rows of one
/// project line up with each other and with the notice that stands in for them when a project is
/// empty, instead of the three columns the hand-built stack produced.
///
/// The mark occupies the project's disclosure column and the name begins where the project icon
/// begins. `SidebarWorkspaceRow` supplies the same zero inset in project and status groupings, so
/// changing status never changes either column.
///
/// The row draws no background of its own. `SidebarView` hands the list one quiet grey for the
/// selected row, in every state, through `sidebarSelection(_:)`. Painting a second highlight in
/// here was what produced the solid dark bar the owner saw.
///
/// Text uses the hierarchical styles rather than fixed label colours, so that it follows whatever
/// ground the list gives it.
struct WorkspaceRow: View {
    var workspace: Workspace
    /// Whether an agent is mid turn in this workspace. Passed in rather than read here, so the row
    /// stays a pure function of its inputs.
    var isRunning: Bool
    var isAwaitingPermission = false
    var isStarting = false
    /// The project's name, drawn in small type above the workspace's own, when no header above the
    /// row says which project it is: the first row of each run of one project's rows in the status
    /// view of several projects, and every row in On hold, which gathers all of them. Nil in the project view, where the header above the row
    /// already says it, and in a status view of one project, which names it once instead. See
    /// `StatusProjectLabelling`.
    var projectLabel: String?
    /// How many subagents the running turn has, and whether their rows are open.
    ///
    /// The count is on the row rather than the rows being always drawn: a fan-out of six puts six
    /// rows in the middle of the pane, each gone a minute later, pushing the work below them down
    /// and back. Pressing the count opens them.
    var subagentCount: Int = 0
    var isShowingSubagents: Bool = false
    var onToggleSubagents: (() -> Void)?
    var showsDiffStats = false
    /// The id of the row being renamed in place, shared across the whole list so only one field
    /// can ever be open.
    @Binding var renaming: WorkspaceID?
    /// Raised to `SidebarWorkspaceRow`, which owns both the confirmation and the call into the
    /// model, so this button and the row's context menu cannot end up on different paths.
    var onArchive: (Workspace) -> Void
    var isArchiveActive = false
    @Binding var archiveRequest: ArchiveRequest?
    var onConfirmArchive: (ArchiveRequest) -> Void = { _ in }

    @Environment(AppModel.self) private var app

    /// How many of this turn's subagents failed, whichever of them still have rows of their own.
    private var subagentFailures: Int { app.subagentFailures(of: workspace.id) }
    /// Whether this row sits on an accent fill, which in the sidebar it never does.
    ///
    /// `sidebarSelection(_:)` pins this to standard, because the sidebar's selection is grey in
    /// every state. It is still read rather than removed, so the row stays right if it is ever
    /// drawn into a list that does paint the accent. Deriving it from the window's active state
    /// instead drew white counts on the grey bar every time focus was in the composer or a terminal.
    @Environment(\.backgroundProminence) private var backgroundProminence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether the pointer is on this row. Per row rather than an id shared across the list, so
    /// crossing the pane lights one row at a time.
    @State private var isHovered = false
    @State private var draft = ""
    /// Whether this rename has already been finished, so the four ways of leaving the field cannot
    /// write the name twice. Reset when the field opens. See `end(_:)`.
    @State private var hasEnded = false
    @FocusState private var fieldFocused: Bool

    private var isRenaming: Bool { renaming == workspace.id }

    private var isEmphasized: Bool { backgroundProminence == .increased }

    var body: some View {
        // Bound once because both the mark and VoiceOver need the same verdict. GitHub's answer is
        // read straight from the shared store rather than passed in, because the sidebar's row
        // builder cannot reach it.
        let pullRequest = WorkspacePullRequests.shared.pullRequest(for: workspace.id)
        let status = WorkspaceStatus.resolve(
            workspace: workspace,
            isRunning: isRunning,
            pullRequest: pullRequest,
            isAwaitingPermission: isAwaitingPermission,
            isStarting: isStarting
        )
        let statusDescription = status.summary(pullRequest: pullRequest)

        Label {
            HStack(spacing: Metrics.spacing) {
                if isRenaming {
                    // The project line stays while the name is edited, so the row keeps its height and the
                    // field does not jump to the middle of it.
                    VStack(alignment: .leading, spacing: 0) {
                        if let projectLabel {
                            SidebarProjectLabel(name: projectLabel, isEmphasized: isEmphasized)
                        }
                        TextField("Workspace name", text: $draft)
                            .textFieldStyle(.plain)
                            // Said rather than inherited, and that is the whole fix. A selected row
                            // hands its contents `Palette.textInverted`, which is white, because the
                            // row behind them is the accent fill. An editing field is not on that
                            // fill: it paints its own light editing background while it has focus, so
                            // the name being typed came out white on white and the row looked empty.
                            // The field's own ink is `labelColor`, which is right against that
                            // background in both appearances and owes nothing to what is behind it.
                            .foregroundStyle(Palette.textPrimary)
                            .focused($fieldFocused)
                            .onSubmit { end(.submitted) }
                            .onExitCommand { end(.escaped) }
                            // Clicking away commits, which is what Finder, Xcode and Mail do and what
                            // this field did not: it stayed open on the row holding uncommitted text
                            // for as long as the window was left alone. Guarded on having had the
                            // focus, so the false this starts at is not read as having lost it.
                            .onChange(of: fieldFocused) { had, has in
                                guard had, !has else { return }
                                end(.focusLost)
                            }
                            .task {
                                draft = workspace.name
                                hasEnded = false
                                // A beat, so the field exists before focus moves to it.
                                try? await Task.sleep(for: .milliseconds(30))
                                fieldFocused = true
                            }
                    }
                } else {
                    titleBlock

                    Spacer(minLength: Metrics.spacingSmall)

                    if workspace.pinned {
                        Image(systemName: "pin.fill")
                            .font(Typo.micro)
                            // The palette's rung rather than AppKit's third, which `textTertiary`
                            // was retuned away from: the system's is 1.9 to 1 and means a disabled
                            // control. Home draws the same pin and always did it this way.
                            .foregroundStyle(
                                isEmphasized ? Palette.textInverted : Palette.textTertiary
                            )
                            .accessibilityLabel("Pinned")
                    }

                    // What is left on the workspace row when a subagent's own row goes.
                    //
                    // A tick leaves nothing: the workspace carrying on already says the work
                    // landed. A cross leaves this, because the workspace row is the one that
                    // persists and a failure nobody saw is the whole risk in removing rows at
                    // all. It also carries the overflow past `SubagentRetention.failureLimit`,
                    // which is what makes capping the crosses safe: three rows and a five here
                    // never disagree about how bad it was. See `SubagentRetention`.
                    if subagentFailures > 0 {
                        Label("\(subagentFailures)", systemImage: "xmark")
                            .font(Typo.micro)
                            .monospacedDigit()
                            .labelStyle(SubagentFailureLabelStyle())
                            .foregroundStyle(isEmphasized ? Palette.textInverted : Palette.negative)
                            .opacity(controlsShown ? 0 : 1)
                            .accessibilityLabel(subagentFailures == 1
                                ? "1 subagent failed this turn"
                                : "\(subagentFailures) subagents failed this turn")
                    }

                    if subagentCount > 0 {
                        subagentCountButton
                            .opacity(controlsShown ? 0 : 1)
                            // The one yielding thing here that is a control, and an invisible
                            // control still takes clicks: hovering a row put a "Show subagents"
                            // hit target nobody could see just inboard of the archive box, so
                            // reaching for the archive occasionally folded a fan-out instead. The
                            // counts beside it need no such line, because a label
                            // takes nothing either way.
                            .allowsHitTesting(!controlsShown)
                    }

                    // In the layout, not overlaid, so a name shares the row with real counts
                    // rather than running underneath them. Hidden whenever the archive control
                    // is shown, including while its confirmation stays open after hover ends.
                    //
                    // **Quiet, where it used to be green and red.** Two coloured numbers on every
                    // row of a dozen made the diff the loudest thing in a pane whose job is to say
                    // which agent wants something, and it is the number people read last. The same
                    // figures in full colour are on Home and in the inspector.
                    if showsDiffStats && workspace.hasDiff {
                        DiffStatLabel(
                            additions: workspace.additions,
                            deletions: workspace.deletions,
                            compact: true,
                            quiet: true
                        )
                        .opacity(controlsShown ? 0 : 1)
                    }
                }
            }
            .modifier(SidebarRowTrailingControl(isShown: controlsShown) { archiveButton })
            .animation(reduceMotion ? nil : Motion.hover, value: isHovered)
        } icon: {
            // Every state draws its mark. For a while only work and answers did, and the branch and
            // pull request states were left to the hover card; when the card came off the row they
            // were left to nothing, and "I can't see the CI status in the sidebar" was the report.
            WorkspaceStatusGlyph(status: status, isOnSelection: isEmphasized)
        }
        // See `SidebarRowLabelStyle`. The mark has to be laid out by this row rather than by the
        // list, or it does not travel with the row when a project folds.
        .labelStyle(SidebarRowLabelStyle())
        // The glyph is the row's whole state in one mark, so VoiceOver has to be told what it
        // means rather than being handed an unlabelled image. It sits on the row: the icon of a
        // `Label` is not a hit target of its own.
        //
        // No tooltip or hover card here. Resting on a row should not cover neighbouring rows with
        // facts already available after selection. VoiceOver still receives the status below.
        .accessibilityValue(statusDescription)
        .contentShape(Rectangle())
        // Command-Backspace is delete-to-start-of-line in a text box, and the menu bar had it
        // for Archive Workspace. See `FocusedValues.isTypingProse`.
        .focusedValue(\.isTypingProse, fieldFocused)
        .onHover { isHovered = $0 }
        // Only rows that exist ask GitHub anything, and the id carries the branch and whether
        // there is any work at all, because both change what is worth asking about.
        .task(id: PullRequestQuestion(
            workspace: workspace.id, branch: workspace.branch, hasDiff: workspace.hasDiff
        )) {
            await WorkspacePullRequests.shared.track(workspace, store: app.store)
        }
        // The list inverts the row's text for us, but a label that carries its own colour, such as
        // the green plus count, has to be told. This is the same signal the inspector's lists send.
        .environment(\.isOnEmphasizedSelection, isEmphasized)
        // On the ROW rather than on the field, because this is the ending the field is not around
        // to see: `SidebarView` closes it whenever the selection moves, and what was typed used to
        // go with it. The row is still in the list when that happens, so this fires and the name is
        // written. See `InPlaceRename`.
        .onChange(of: isRenaming) { was, now in
            guard was, !now else { return }
            end(.dismissed)
        }
    }

    // MARK: - Title

    /// The workspace's name, with its project above it when the row has to say one.
    ///
    /// The colour tag stays on the name's own line, right after it where Finder puts a tag on a
    /// file. Drawn only when there is one, so an unmarked pane looks exactly as it did. It carries
    /// its own accessibility label here, unlike on Home, because this row exposes its children
    /// rather than merging them into one sentence.
    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let projectLabel {
                SidebarProjectLabel(name: projectLabel, isEmphasized: isEmphasized)
            }
            HStack(spacing: Metrics.spacing) {
                WorkspaceNameText(workspace, isUnread: workspace.unread)
                    .lineLimit(1)
                    .truncationMode(.tail)
                WorkspaceColourDot(
                    hex: workspace.colour,
                    accessibilityName: workspace.colourDescription
                )
            }
        }
    }

    // MARK: - Subagents

    /// How many subagents this turn has, as the control that folds their rows away.
    ///
    /// **It opened them, once, and the default was the other way round.** The argument for a count
    /// standing in for the rows was that the rows are the loudest thing a turn does to this pane:
    /// they arrive several at a time in the middle of the list, push everything below them down,
    /// and leave a minute later. What that missed is that a reader who has to click to find out
    /// what a fan-out is doing is a reader who does not know there is anything to click. The rows
    /// are already bounded from the other end, which is what makes open affordable: a success is
    /// gone 2.5 seconds after it lands, crosses stop at three, and a backgrounded command never
    /// had a row at all. See `SubagentRetention`. So the count stays as the fold, for the
    /// workspace that spawns a dozen, and the rows are drawn until somebody says otherwise. See
    /// `SubagentDisclosure`.
    ///
    /// Set in the pane's smallest figure, in the accent, so it reads as a live count rather than as
    /// a badge. It yields to the hover controls like the diff stat beside it.
    private var subagentCountButton: some View {
        Button {
            onToggleSubagents?()
        } label: {
            HStack(spacing: Metrics.spacingHair) {
                Image(systemName: "chevron.right")
                    .font(.system(size: SidebarMetrics.caretSize - 2, weight: .semibold))
                    .rotationEffect(.degrees(isShowingSubagents ? 90 : 0))
                Text(subagentCount.formatted(Figures.count))
                    .font(Typo.micro)
                    .monospacedDigit()
            }
            .foregroundStyle(isEmphasized ? Palette.textInverted : Palette.accent)
            .padding(.horizontal, Metrics.spacingSmall)
            .frame(height: SidebarMetrics.rowButton)
            .background(
                isEmphasized ? Color.clear : Palette.accent.opacity(0.12),
                in: Capsule()
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : Motion.hover, value: isShowingSubagents)
        .help(isShowingSubagents ? "Hide subagents" : "Show subagents")
        .accessibilityLabel(subagentCount == 1
            ? "1 subagent in this turn"
            : "\(subagentCount) subagents in this turn")
        .accessibilityValue(isShowingSubagents ? "Showing" : "Hidden")
    }

    // MARK: - Trailing

    /// Whether the hover control is being shown. Never while renaming: the field owns the
    /// whole row, and controls drawn over its trailing edge would sit on the text being typed.
    private var controlsShown: Bool { (isHovered || isArchiveActive) && !isRenaming }

    private var archiveButton: some View {
        Button {
            onArchive(workspace)
        } label: {
            Image(systemName: "archivebox")
                .font(Typo.caption)
                .frame(width: SidebarMetrics.rowButton, height: SidebarMetrics.rowButton)
                // The padding is the click target and it is inside the label, because a button's
                // hit area is its label. A `contentShape` outside the button widens nothing.
                .contentShape(RoundedRectangle(cornerRadius: Metrics.cornerSmall))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEmphasized ? Palette.textInverted : Palette.textSecondary)
        // One notation for a shortcut in a tooltip, everywhere: the glyphs, in brackets, after
        // the sentence. The app had three, and this row was the one that wrote two spaces and
        // no brackets. Another was `ComposerStopButton`, which spelled the keys out in words.
        .help("Archive workspace (\(MenuBarCatalogue[.archive].keyText))")
        .accessibilityLabel("Archive \(workspace.name)")
        .archiveConfirmation($archiveRequest, arrowEdge: .leading, onConfirm: onConfirmArchive)
    }

    // MARK: - Renaming

    /// One door out of the field, for all four ways of leaving it.
    ///
    /// `hasEnded` is what stops the name being written twice. Ending the rename clears `renaming`,
    /// which both removes the field (so the focus change fires) and flips `isRenaming` (so the
    /// row's own watcher fires), and the write is asynchronous, so the second caller would still
    /// see the old name and ask for the same rename again.
    private func end(_ ending: InPlaceRename.Ending) {
        guard !hasEnded else { return }
        hasEnded = true
        // Only if the field is still this row's. Starting a rename on another row is what ends
        // this one, and clearing the shared id unconditionally would close the field that had just
        // been opened over there.
        if renaming == workspace.id { renaming = nil }
        guard case .commit(let name) = InPlaceRename.outcome(
            ending, draft: draft, current: workspace.name
        ) else { return }
        Task { await app.rename(workspace, to: name) }
    }
}

/// What is worth asking GitHub about again, as a value rather than as the interpolated string this
/// used to be: that string was built on every pass of every row and never read, because a `.task`
/// id is only ever compared.
private struct PullRequestQuestion: Hashable, Sendable {
    var workspace: WorkspaceID
    var branch: String
    var hasDiff: Bool
}

/// The cross and its count, set tight so the pair reads as one mark rather than as an icon beside
/// a number. The same shape the subagent rows use, at the same size the diff stat beside it uses.
private struct SubagentFailureLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Metrics.spacingTight) {
            configuration.icon
            configuration.title
        }
    }
}

struct SidebarRowTrailingControl<Control: View>: ViewModifier {
    /// Whether the control is being shown, which the row decides: hovered, or held open by an
    /// archive question it raised, and never while its name is being edited.
    var isShown: Bool
    @ViewBuilder var control: () -> Control

    /// The width the controls cover when they are shown: the archive button alone.
    static var controlsWidth: CGFloat { SidebarMetrics.rowButton }

    /// How far the content underneath fades before the controls begin, so a name that reaches
    /// them is cut with a fade rather than a cliff.
    static var controlsFade: CGFloat { 12 }

    /// The row's hover control, drawn over the trailing edge while the pointer is on the row.
    ///
    /// Conductor swaps the counts for the controls under the pointer, the owner asked for the
    /// same, and a swap is the right shape here because the two are never both worth reading: the
    /// counts say how much changed and the controls are what you reach for when you have finished
    /// reading them.
    ///
    /// **An overlay, not a layout slot, and the difference is forty points of every name.** The
    /// first build kept the controls in the row's layout at every moment, at opacity nought
    /// inside a `ZStack` with the counts, so that nothing could move when the pointer landed. It
    /// worked, and it charged every row the width of both buttons whether anything would ever
    /// draw there or not: the owner measured names in his own sidebar truncating some seventy
    /// points short of the row's edge and asked for the room back. So the guarantee is now kept
    /// the other way round. The controls take no layout space at all, the name runs to the row's
    /// edge, and when the pointer arrives the trailing region YIELDS instead of the name
    /// reflowing: `trailingYield` fades out whatever the controls would land on and the controls
    /// draw on the cleared ground. Nothing moves in either direction, because nothing's measured
    /// size ever changes.
    ///
    /// What yields is whatever happens to live in the last fifty points: usually the counts,
    /// sometimes the pin or the tail of a long name. The counts always yielded; the pin and the
    /// tail are new to it, which is a real cost, and it is the right side of the trade because
    /// hovering is the reading state of one row under the pointer while rest is the reading state
    /// of the whole pane. Everything comes back the moment the pointer leaves.
    ///
    /// The reveal arrives from nothing rather than from a resting highlight. The project `+` is
    /// present at rest because creating is the thing anyone does
    /// often enough to go looking for. Archiving is the opposite, and a column of archive boxes
    /// down a pane whose job is to name the work would read as an invitation. The menu is the same
    /// argument: a column of ellipses says nothing about any of the rows it is drawn on.
    ///
    /// There used to be a menu beside the archive, drawing `WorkspaceMenuItems`, the same items
    /// the row's right click offers. It went because it was that and nothing more: a second door
    /// to a menu everyone already opens with a right click, costing twenty points of every hovered
    /// name. Archive stays because it is the one thing people reach for often enough to want it
    /// under the pointer, and it is still in the right click menu for anyone who looks there.
    func body(content: Content) -> some View {
        content
            .mask { trailingYield }
            .overlay(alignment: .trailing) {
                control()
                    .opacity(isShown ? 1 : 0)
                    // An invisible control still takes clicks, which over the trailing edge of a
                    // row would be the worst possible bug in a destructive one. The pointer has to
                    // be on the row for it to be drawn at all, so this costs nothing real.
                    .allowsHitTesting(isShown)
            }
    }

    /// The mask that clears the ground under the controls while they are shown.
    ///
    /// A full rectangle at rest, so it changes nothing. On hover the last button-width is clear,
    /// with a short fade leading into it. Drawing the mask's alpha directly avoids the
    /// `destinationOut` compositing group, which could leave a list row entirely blank until hover
    /// caused SwiftUI to redraw it.
    ///
    /// A mask on the content rather than a plate behind the controls, because the row does not
    /// know what it is sitting on: the accent fill when selected with the keyboard, the quiet
    /// grey when selected without it, bare sidebar material otherwise. Erasing the content shows
    /// the true ground, whichever that is, so the buttons stand on the same fill as the rest of
    /// the row.
    private var trailingYield: some View {
        HStack(spacing: 0) {
            Rectangle()
            LinearGradient(
                colors: [.white, isShown ? .clear : .white],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: Self.controlsFade)
            Color.white.opacity(isShown ? 0 : 1)
                .frame(width: Self.controlsWidth)
        }
    }
}
