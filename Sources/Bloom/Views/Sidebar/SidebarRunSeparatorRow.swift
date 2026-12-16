import SwiftUI
import BloomCore

/// The name above a run of one project's rows, where no project header says it. See `ProjectRuns`.
///
/// A row of the list rather than part of the workspace under it, so it is never selected, hovered
/// or archived with one.
struct SidebarRunSeparatorRow: View {
    var title: String

    @Environment(\.sidebarRowIndent) private var rowIndent

    var body: some View {
        Text(title)
            .font(Typo.micro)
            .foregroundStyle(Palette.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
            // Pushed down inside the list's fixed pitch, nearer the rows it names than the ones
            // above. `SidebarOnHoldGap` counts this as an ordinary row, so it has to stay within
            // that pitch.
            .padding(.top, Metrics.spacingWide)
            .padding(.leading, rowIndent)
            .padding(.trailing, Metrics.spacing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
