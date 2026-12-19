import SwiftUI
import BloomCore

/// The archive question asked on the window, in Bloom's own cards rather than one system alert.
///
/// The system dialogue takes a single run of text, so who asked, why, what happens and what would
/// be lost all arrived in the same ink, and the one line that decides the answer was the fifth
/// paragraph. Here each is its own block and only a real loss is red: ignored files stay in
/// secondary ink, for the reason `ArchiveRequest.Severity` gives.
///
/// The words are all `ArchiveRequest`'s. The keys are `ConfirmationSheet`'s, and its `Keys` note
/// says why: Escape keeps the workspace, Return does nothing, and the keyboard starts on Keep.
///
/// `AlertRole` is added where this is presented rather than in here, because it is an AppKit view
/// and `ImageRenderer` paints one as a yellow placeholder over the whole page.
struct ArchiveConfirmationSheet: View {
    let request: ArchiveRequest
    let repo: Repo?
    let onConfirm: (ArchiveRequest) -> Void
    let onCancel: () -> Void
    @FocusState private var focus: Field?

    private enum Field: Hashable { case cancel, confirm }

    private enum Layout {
        static let width: CGFloat = 480
        /// Past this the body scrolls, so the buttons stay on a small window.
        static let maxBodyHeight: CGFloat = 440
        static let projectIcon: CGFloat = 32
        static let plateTint = 0.13
        /// macOS 26 sheets have deep, rounded corners. Content and buttons sit this far in so
        /// the corner does not crowd them, as in the system's own sheets.
        static let margin: CGFloat = 20
        static let sectionSpacing: CGFloat = 16
        /// The card radius stays concentric with the sheet corner: Apple's rule is the outer
        /// radius minus the margin between the two.
        static let cardCorner: CGFloat = 12
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            // The content as it is when it fits. A bare ScrollView takes every point offered, so a
            // two line question would stand as tall as the longest one.
            ViewThatFits(in: .vertical) {
                details
                ScrollView { details }
            }
            .frame(maxHeight: Layout.maxBodyHeight)
            footer
        }
        .frame(width: Layout.width)
        .background(Palette.surface)
        .defaultFocus($focus, .cancel)
    }

    // MARK: - Parts

    private var header: some View {
        HStack(spacing: Metrics.gutter) {
            RepoIcon(repo: repo, size: Layout.projectIcon)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                Text("Archive this workspace?")
                    .font(Typo.title)
                    .foregroundStyle(Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(request.workspace.name)
                    .font(Typo.label)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding([.horizontal, .top], Layout.margin)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            if request.requesterSentence != nil || request.reason != nil {
                requesterCard
            }

            paragraph(request.outcome, font: Typo.body, ink: Palette.textPrimary)

            if !request.losses.isEmpty {
                card(
                    ArchiveRequest.lossesHeading, symbol: "exclamationmark.triangle.fill",
                    ink: Palette.negative, wash: Palette.lossWash, border: Palette.lossBorder
                ) {
                    ForEach(request.losses, id: \.self) { loss in
                        bullet(loss, font: Typo.body, ink: Palette.textPrimary)
                    }
                }
            }

            ForEach(request.warnings, id: \.self) { warning in
                Callout(text: warning, symbol: "questionmark.circle.fill", tone: .warning)
            }

            if !request.notes.isEmpty {
                VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                    paragraph(ArchiveRequest.notesHeading, font: Typo.caption, ink: Palette.textSecondary)
                    ForEach(request.notes, id: \.self) { note in
                        bullet(note, font: Typo.caption, ink: Palette.textSecondary)
                    }
                }
            }
        }
        .padding(.horizontal, Layout.margin)
        .padding(.vertical, Layout.sectionSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The agent's own words under who said them. A question asked again carries the reason and
    /// no longer says who asked, so the heading has a wording for that too.
    private var requesterCard: some View {
        card(
            request.requesterSentence ?? "Reason given by the agent that asked:",
            symbol: "sparkles",
            ink: Palette.accent, wash: Palette.questionWash, border: Palette.questionBorder
        ) {
            if let reason = request.reason {
                paragraph(reason, font: Typo.body, ink: Palette.textPrimary)
                    .textSelection(.enabled)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: Metrics.spacingWide) {
            Spacer(minLength: 0)
            Button(request.cancelLabel, action: onCancel)
                .buttonStyle(.bordered)
                .focused($focus, equals: .cancel)
                .keyboardShortcut(.cancelAction)
            confirmButton
        }
        .controlSize(.large)
        .padding([.horizontal, .bottom], Layout.margin)
        .padding(.top, Metrics.spacingSmall)
    }

    /// Red only when something is lost. Tinted rather than filled, as `ConfirmationSheet` does:
    /// a filled button recommends, and this is the last answer to recommend.
    private var confirmButton: some View {
        Button { onConfirm(request) } label: {
            Text(request.confirmLabel)
                .foregroundStyle(request.isDestructive ? Palette.negative : Palette.textPrimary)
        }
        .buttonStyle(.bordered)
        .background(
            Capsule().fill(request.isDestructive ? Palette.negative.opacity(Layout.plateTint) : .clear)
        )
        .focused($focus, equals: .confirm)
    }

    // MARK: - Pieces

    private func card<Content: View>(
        _ heading: String, symbol: String, ink: Color, wash: Color, border: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.spacingWide) {
            Image(systemName: symbol)
                .font(Typo.caption)
                .foregroundStyle(ink)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Metrics.spacing) {
                paragraph(heading, font: Typo.labelEmphasis, ink: ink)
                content()
            }
        }
        .padding(Metrics.gutter)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(wash, in: RoundedRectangle(cornerRadius: Layout.cardCorner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Layout.cardCorner, style: .continuous)
                .strokeBorder(border, lineWidth: Metrics.outline)
        )
        .accessibilityElement(children: .contain)
    }

    private func bullet(_ text: String, font: ScaledFont, ink: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.spacing) {
            Text("\u{2022}")
                .font(font)
                .foregroundStyle(ink)
                .accessibilityHidden(true)
            paragraph(text, font: font, ink: ink)
        }
    }

    private func paragraph(_ text: String, font: ScaledFont, ink: Color) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(ink)
            .fixedSize(horizontal: false, vertical: true)
    }
}
