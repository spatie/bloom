import SwiftUI
import AppKit
import BloomCore

/// The workspace's references, one line above the composer: a chip per link, and a chevron that
/// opens the whole list. Nothing at all when there are none.
///
/// The line is a fixed height and the list is a popover, so opening it never changes the
/// composer's measured height and the transcript's clearance with it. See `ComposerRoom`.
struct WorkspaceReferencesBand: View {
    let model: WorkspaceModel

    @State private var list: WorkspaceReferenceList
    @State private var isShowingList = false
    @State private var startsAdding = false
    /// The chip being carried, how far, and where it would land. A `DragGesture` rather than a
    /// system drag, as the tab strip's: `.draggable` never started on a button in a scroll view.
    @State private var carried: WorkspaceReferenceID?
    @State private var carryOffset: CGFloat = 0
    @State private var landing: WorkspaceReferenceID?
    @State private var spans: [WorkspaceReferenceID: WorkspaceReference.ChipSpan] = [:]
    /// Set while a drag is under way so the release does not also count as a click on the chip.
    @State private var suppressesClick = false
    /// The chip whose card is showing above it. A popover rather than `.help`, which did not
    /// appear on these chips, and which cannot be placed.
    @State private var hovered: WorkspaceReferenceID?
    /// A chip with no link, clicked: its card stays open until the reader clicks elsewhere.
    @State private var pinned: WorkspaceReferenceID?
    @State private var hoverTask: Task<Void, Never>?

    static let height: CGFloat = Metrics.rowHeight
    private nonisolated static let chipSpace = "workspaceReferenceChips"
    /// A press that moves less than this is a click, as in the tab strip.
    private static let dragThreshold: CGFloat = 4
    /// Long enough that sweeping the pointer along the band does not flash a card per chip.
    private static let hoverDelay = Duration.milliseconds(400)
    private static let chipMaxWidth: CGFloat = 220

    init(model: WorkspaceModel) {
        self.model = model
        _list = State(initialValue: WorkspaceReferenceList(workspaceID: model.workspace.id))
    }

    var body: some View {
        content
            .task(id: model.workspace.id) { await list.watch(store: model.store) }
    }

    @ViewBuilder
    private var content: some View {
        // A clear view rather than nothing, so the task above has something to run on.
        if list.showsBand {
            band
        } else {
            // Only the `+`, laid over the transcript's foot so an empty workspace costs no height.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 0)
                .overlay(alignment: .bottomTrailing) {
                    withListPopover(addButton.glassEffect(.regular, in: Circle()))
                        .padding(.bottom, Metrics.spacingSmall)
                }
        }
    }

    private var band: some View {
        HStack(spacing: Metrics.spacingSmall) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Metrics.spacingSmall) {
                    ForEach(list.references) { reference in
                        chip(reference)
                    }
                }
                .coordinateSpace(.named(Self.chipSpace))
            }
            addButton
            listButton
        }
        .padding(.leading, Metrics.spacingSmall)
        .frame(height: Self.height)
        // One glass shape for the line, as the composer has: the transcript scrolls under it,
        // and glass on each chip escapes the scroll view's clip.
        .glassEffect(.regular, in: Capsule())
        .modifier(ListPopover(isPresented: $isShowingList, startsAdding: startsAdding, model: model, list: list))
        .padding(.bottom, Metrics.spacingSmall)
    }

    private func withListPopover(_ content: some View) -> some View {
        content.modifier(ListPopover(isPresented: $isShowingList, startsAdding: startsAdding, model: model, list: list))
    }

    private var addButton: some View {
        Button {
            showList(adding: true)
        } label: {
            // A note with a plus rather than a bare plus, which next to a composer reads as "new chat".
            Image(systemName: "note.text.badge.plus")
                .imageScale(.small)
                .frame(width: Self.height, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.textSecondary)
        .help("Add a reference")
        .accessibilityLabel("Add a reference")
    }

    private func chip(_ reference: WorkspaceReference) -> some View {
        Button {
            open(reference)
        } label: {
            Label(reference.title, systemImage: WorkspaceReferenceSymbol.name(for: reference))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: Self.chipMaxWidth)
                .padding(.horizontal, Metrics.spacingWide)
                .padding(.vertical, Metrics.spacingTight)
                .background(Palette.hover, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .font(Typo.caption)
        .foregroundStyle(Palette.textSecondary)
        .onHover { inside in hover(reference.id, inside) }
        .popover(isPresented: Binding(
            get: { (hovered == reference.id || pinned == reference.id) && carried == nil },
            set: { shown in
                guard !shown else { return }
                if hovered == reference.id { hovered = nil }
                if pinned == reference.id { pinned = nil }
            }
        ), arrowEdge: .top) {
            WorkspaceReferenceCard(reference: reference)
        }
        .contextMenu {
            WorkspaceReferenceActions.menu(for: reference, model: model, list: list)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.chipSpace)) } action: { frame in
            spans[reference.id] = .init(id: reference.id, minX: frame.minX, width: frame.width)
        }
        .offset(x: offset(of: reference.id))
        .zIndex(carried == reference.id ? 1 : 0)
        .animation(.snappy, value: carried == reference.id ? nil : landing)
        .simultaneousGesture(
            DragGesture(minimumDistance: Self.dragThreshold, coordinateSpace: .named(Self.chipSpace))
                .onChanged { value in carry(reference.id, value) }
                .onEnded { _ in drop() }
        )
    }

    /// The carried chip follows the pointer; the others slide aside by its width to open the gap
    /// where it will land, as the tab strip's neighbours do.
    private func offset(of id: WorkspaceReferenceID) -> CGFloat {
        guard let carried else { return 0 }
        if id == carried { return carryOffset }
        let step = (spans[carried]?.width ?? 0) + Metrics.spacingSmall
        let shift = WorkspaceReference.shifts(list.references.map(\.id), moving: carried, before: landing)[id] ?? 0
        return CGFloat(shift) * step
    }

    private func hover(_ id: WorkspaceReferenceID, _ inside: Bool) {
        hoverTask?.cancel()
        guard inside else {
            if hovered == id { hovered = nil }
            return
        }
        guard pinned != id else { return }
        hoverTask = Task { @MainActor in
            try? await Task.sleep(for: Self.hoverDelay)
            guard !Task.isCancelled, carried == nil else { return }
            hovered = id
        }
    }

    private func carry(_ id: WorkspaceReferenceID, _ value: DragGesture.Value) {
        hoverTask?.cancel()
        hovered = nil
        pinned = nil
        suppressesClick = true
        carried = id
        carryOffset = value.translation.width
        landing = WorkspaceReference.dropTarget(
            pointerX: value.location.x, spans: Array(spans.values), moving: id
        )
    }

    private func drop() {
        // One unanimated step: the order changes and the offsets go, so nothing slides back.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let carried { list.move(carried, before: landing, store: model.store) }
            carried = nil
            carryOffset = 0
            landing = nil
        }
        // After this release has been delivered to the chip's button, which must not open it.
        DispatchQueue.main.async { suppressesClick = false }
    }

    private var listButton: some View {
        Button {
            showList()
        } label: {
            Image(systemName: "chevron.up")
                .imageScale(.small)
                .overlay(alignment: .topTrailing) {
                    if list.hasUnseen {
                        Circle()
                            .fill(Palette.accent)
                            .frame(width: Metrics.spacing, height: Metrics.spacing)
                            .offset(x: Metrics.spacingSmall, y: -Metrics.spacingSmall)
                    }
                }
                .frame(width: Self.height, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.textSecondary)
        .help(list.hasUnseen ? "References (the agent added, changed or removed one)" : "References")
        .accessibilityLabel(list.hasUnseen ? "References, with changes from the agent" : "References")
    }

    /// Deferred to the next turn of the run loop: set during a chip's click inside the scroll
    /// view, the popover did not appear and only the tooltip stayed.
    private func showList(adding: Bool = false) {
        Task { @MainActor in
            startsAdding = adding
            isShowingList = true
        }
    }

    /// Command-click goes to the default browser, as it does for a link in the transcript.
    /// A link opens; a chip without one keeps its card open, which is all there is to see of it.
    private func open(_ reference: WorkspaceReference) {
        guard !suppressesClick else { return }
        hoverTask?.cancel()
        guard reference.url != nil else {
            pinned = reference.id
            return
        }
        hovered = nil
        WorkspaceReferenceActions.open(
            reference, in: model, externally: NSEvent.modifierFlags.contains(.command)
        )
    }
}

/// The references popover, on whichever view anchors it: the band, or the lone `+`.
private struct ListPopover: ViewModifier {
    @Binding var isPresented: Bool
    let startsAdding: Bool
    let model: WorkspaceModel
    let list: WorkspaceReferenceList

    func body(content: Content) -> some View {
        content
            .popover(isPresented: $isPresented, arrowEdge: .top) {
                WorkspaceReferencesPopover(model: model, list: list, startsAdding: startsAdding)
            }
            // On close rather than open: the band may only be showing for an unseen removal, and
            // marking it seen while open would take the popover's anchor away.
            .onChange(of: isPresented) { _, showing in
                if !showing { list.markSeen() }
            }
    }
}
