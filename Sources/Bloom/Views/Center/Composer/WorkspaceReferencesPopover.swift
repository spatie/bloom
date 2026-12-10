import SwiftUI
import AppKit
import BloomCore

/// The whole list of a workspace's references, and the form to add or edit one by hand.
struct WorkspaceReferencesPopover: View {
    let model: WorkspaceModel
    let list: WorkspaceReferenceList

    @State private var editing: WorkspaceReferenceDraft?
    /// Opened by a `+`: closing the form closes the popover rather than revealing the list.
    private let opensOnForm: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var showsRemoved = false
    @State private var problem: String?

    /// `startsAdding` opens straight on the add form, for the `+` beside the composer.
    init(model: WorkspaceModel, list: WorkspaceReferenceList, startsAdding: Bool = false) {
        self.model = model
        self.list = list
        _editing = State(initialValue: startsAdding ? WorkspaceReferenceDraft() : nil)
        opensOnForm = startsAdding
    }

    private static let width: CGFloat = 380
    private static let listMaxHeight: CGFloat = 360

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            if let editing {
                WorkspaceReferenceForm(
                    draft: editing, model: model, list: list,
                    onSaved: { dismiss() },
                    onCancel: { if opensOnForm { dismiss() } else { self.editing = nil } }
                )
            } else {
                header
                rows
                Text("Drag the chips above the composer to reorder.")
                    .font(Typo.micro)
                    .foregroundStyle(Palette.textTertiary)
                if !list.removed.isEmpty {
                    removedSection
                }
                if let problem {
                    Text(problem).font(Typo.micro).foregroundStyle(Palette.warning)
                }
                Text("Never keep a password here: note where the secret is kept instead.")
                    .font(Typo.micro)
                    .foregroundStyle(Palette.textTertiary)
                    // Wraps rather than truncating: the popover's width is fixed.
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Metrics.gutter)
        .frame(width: Self.width)
    }

    private var header: some View {
        HStack {
            Text("References").font(Typo.captionEmphasis)
            Spacer()
            Button("Add", systemImage: "plus") { editing = WorkspaceReferenceDraft() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Add a reference")
        }
    }

    private var rows: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.spacingWide) {
                ForEach(list.references) { reference in
                    row(reference)
                }
            }
        }
        .frame(maxHeight: Self.listMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var removedSection: some View {
        DisclosureGroup("Removed (\(list.removed.count))", isExpanded: $showsRemoved) {
            VStack(alignment: .leading, spacing: Metrics.spacing) {
                ForEach(list.removed) { reference in
                    removedRow(reference)
                }
            }
            .padding(.top, Metrics.spacingSmall)
        }
        .font(Typo.caption)
        .foregroundStyle(Palette.textSecondary)
    }

    private func removedRow(_ reference: WorkspaceReference) -> some View {
        HStack(spacing: Metrics.spacing) {
            Image(systemName: WorkspaceReferenceSymbol.name(for: reference))
                .frame(width: Metrics.gutter * 2)
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text(reference.title).font(Typo.caption).lineLimit(1)
                if let removal = reference.removal {
                    Text(WorkspaceReferenceActions.removalLine(removal))
                        .font(Typo.micro)
                        .foregroundStyle(Palette.textTertiary)
                }
            }
            Spacer(minLength: 0)
            Button("Restore") {
                Task { problem = await list.restore(reference.id, store: model.store) }
            }
            .buttonStyle(.borderless)
            .font(Typo.micro)
        }
        .foregroundStyle(Palette.textSecondary)
    }

    private func row(_ reference: WorkspaceReference) -> some View {
        HStack(alignment: .top, spacing: Metrics.spacing) {
            Image(systemName: WorkspaceReferenceSymbol.name(for: reference))
                .foregroundStyle(Palette.textSecondary)
                .frame(width: Metrics.gutter * 2)
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                HStack(spacing: Metrics.spacingSmall) {
                    Text(reference.title).font(Typo.caption).lineLimit(2)
                    if reference.source == .agent {
                        Text("Agent")
                            .font(Typo.micro)
                            .foregroundStyle(Palette.textTertiary)
                    }
                }
                if let address = reference.url {
                    Button {
                        WorkspaceReferenceActions.open(
                            reference, in: model, externally: NSEvent.modifierFlags.contains(.command)
                        )
                    } label: {
                        Text(address)
                            .font(Typo.micro)
                            .foregroundStyle(Palette.link)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.plain)
                }
                if !reference.detail.isEmpty {
                    Text(reference.detail)
                        .font(Typo.micro)
                        .foregroundStyle(Palette.textSecondary)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("Edit…") { editing = WorkspaceReferenceDraft(reference) }
                WorkspaceReferenceActions.menu(for: reference, model: model, list: list)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
        }
    }
}
