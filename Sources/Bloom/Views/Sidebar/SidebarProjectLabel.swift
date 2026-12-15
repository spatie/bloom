import SwiftUI
import BloomCore

/// The project's name in small type above a workspace's own, for a row that has to say it itself.
///
/// It opens a run of one project's rows in the status view, and heads every held workspace. One
/// view for the stored row and for the row of a worktree still being cut, so the second can be
/// replaced by the first without the name moving. See `StatusProjectLabelling`.
struct SidebarProjectLabel: View {
    var name: String
    /// Whether the row is on the accent fill, where tertiary ink would vanish.
    var isEmphasized = false

    var body: some View {
        Text(name)
            .font(Typo.micro)
            .foregroundStyle(isEmphasized ? Palette.textInverted : Palette.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
            // Room above it, because it opens a run: the name is what separates one project's rows
            // from the last one's, and with none the label sits against the row above. It counts
            // towards a held row's height, which `SidebarMetrics.heldRowPitch` has to clear.
            .padding(.top, Metrics.spacingSmall)
            .accessibilityHidden(true)
    }
}
