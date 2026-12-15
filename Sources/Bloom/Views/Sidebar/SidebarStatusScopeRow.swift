import SwiftUI
import BloomCore

/// The line that names the project when the status view is drawing only one.
///
/// With one project in the list a name on every row would say the same word down the whole pane,
/// and no name leaves the reader without a way to tell whose list this is. So it is said once, at
/// the top, with the project's tile and a hairline under it that separates the scope from the
/// sections it applies to. Several projects name the first row of each run instead, and this row is
/// not built. See `StatusProjectLabelling`.
///
/// Set in the label size rather than the heading's micro caps: it names a thing, where the
/// headings under it classify the work.
struct SidebarStatusScopeRow: View {
    /// Nil only for a project that has gone between the rows being built and drawn, in which case
    /// the row is empty rather than naming a project the pane no longer has.
    var repo: Repo?

    @Environment(\.sidebarRowIndent) private var rowIndent

    var body: some View {
        if let repo {
            HStack(spacing: Metrics.spacing) {
                RepoIcon(repo: repo, size: Metrics.repoIcon)
                Text(repo.name)
                    .font(Typo.label)
                    .fontWeight(.semibold)
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.leading, rowIndent)
            .padding(.trailing, Metrics.spacing)
            .padding(.vertical, Metrics.spacingSmall)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Divider().padding(.leading, rowIndent)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isHeader)
            .accessibilityLabel("Project \(repo.name)")
        }
    }
}
