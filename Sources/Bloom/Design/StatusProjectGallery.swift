import SwiftUI
import BloomCore

/// The status view's two ways of saying which project a row belongs to, drawn by the real rows.
///
/// In that view the rows of every project are interleaved by what each agent is doing, so what
/// names the project depends on how many are in the list: the first row of each run of one
/// project's rows names it when there are several, and one line above the sections names it when there is one. The decision is
/// `StatusProjectLabelling`; this page is what it looks like, so the two can be judged beside the
/// plain project view's rows rather than described. Nothing on it is hand drawn: the rows are
/// `WorkspaceRow` and the scope line is `SidebarStatusScopeRow`.
///
/// Nothing is running, for the reason `SidebarIndentGallery` gives. The title bar is not on this
/// page either: it is a toolbar item, and an offscreen render cannot host one.
///
/// Rendered offscreen by `--snapshot` as `status-project-<appearance>.png`.
struct StatusProjectGallery: View {
    var app: AppModel

    @State private var renaming: WorkspaceID?

    private static let now = Date(timeIntervalSince1970: 1_750_000_000)

    private static let bloom = Repo(id: RepoID("bloom"), name: "bloom", path: "/x/b", accent: Accent.all[0])
    private static let mobile = Repo(
        id: RepoID("mobile"), name: "laravel-mobile-pass", path: "/x/m", accent: Accent.all[2]
    )
    private static let api = Repo(id: RepoID("api"), name: "api", path: "/x/a", accent: Accent.all[3])

    private struct Sample: Identifiable {
        var id: String { name }
        var repo: Repo
        var name: String
        var isAwaitingPermission = false
        var unread = false
        var changed = false
    }

    private static let several: [(SidebarStatusGroup, [Sample])] = [
        (.needsYou, [
            Sample(repo: bloom, name: "show project name in list", isAwaitingPermission: true),
            Sample(repo: bloom, name: "retry the webhook", isAwaitingPermission: true),
            Sample(repo: api, name: "rate limit headers", isAwaitingPermission: true),
        ]),
        (.idle, [
            Sample(repo: mobile, name: "one door out", changed: true),
            Sample(repo: mobile, name: "drop the old route"),
            Sample(repo: mobile, name: "fix the carry-on binding when the account switches"),
            Sample(repo: bloom, name: "explain X in ten paragraphs"),
            Sample(repo: bloom, name: "test run"),
        ]),
    ]

    private static let single: [(SidebarStatusGroup, [Sample])] = [
        (.needsYou, [Sample(repo: bloom, name: "show project name in list", isAwaitingPermission: true)]),
        (.readyToRead, [Sample(repo: bloom, name: "checks that go quiet", unread: true)]),
        (.idle, [
            Sample(repo: bloom, name: "one door out", changed: true),
            Sample(repo: bloom, name: "fix the carry-on binding when the account switches"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Status view: which project?")
                .font(Typo.title)

            HStack(alignment: .top, spacing: 20) {
                pane("Several projects: a name opens each run") { list(Self.several, labelled: true) }
                pane("One project: named once, above the list") {
                    SidebarStatusScopeRow(repo: Self.bloom)
                        .frame(minHeight: Self.listRowMinimum)
                        .padding(.leading, SidebarMetrics.rowIndent)
                    list(Self.single, labelled: false)
                }
            }
        }
        .padding(Metrics.gutter)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.windowBackground)
        .environment(app)
        // The status view's own, which is none: the list's inset stands in for it on this page.
        .environment(\.sidebarRowIndent, 0)
    }

    private func pane(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Typo.label)
                .foregroundStyle(Palette.textSecondary)
            VStack(alignment: .leading, spacing: 0) { rows() }
                .frame(width: 260, alignment: .leading)
                .background(Palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func list(_ sections: [(SidebarStatusGroup, [Sample])], labelled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections, id: \.0) { group, samples in
                SidebarStatusHeadingRow(
                    group: group, count: samples.count, isFolded: false, onToggleFold: nil
                )
                .padding(.leading, SidebarMetrics.rowIndent)
                .frame(height: 28)
                let starts = StatusProjectLabelling.runStarts(samples.map(\.repo.id))
                ForEach(Array(samples.enumerated()), id: \.element.id) { index, sample in
                    row(sample, labelled: labelled && starts[index])
                }
            }
        }
    }

    private func row(_ sample: Sample, labelled: Bool) -> some View {
        WorkspaceRow(
            workspace: Workspace(
                repoID: sample.repo.id,
                name: sample.name,
                branch: sample.name.replacingOccurrences(of: " ", with: "-"),
                path: "/tmp/worktree",
                baseBranch: "main",
                createdAt: Self.now,
                lastActivityAt: Self.now,
                additions: sample.changed ? 41 : 0,
                deletions: sample.changed ? 12 : 0,
                changedFiles: sample.changed ? 4 : 0,
                unread: sample.unread
            ),
            isRunning: false,
            isAwaitingPermission: sample.isAwaitingPermission,
            projectLabel: labelled ? sample.repo.name : nil,
            renaming: $renaming,
            onArchive: { _ in },
            archiveRequest: .constant(nil)
        )
        .padding(.leading, SidebarMetrics.rowIndent)
        .frame(minHeight: Self.listRowMinimum)
    }

    /// The pitch the sidebar's `List` gives every row, which a plain stack does not.
    private static let listRowMinimum: CGFloat = 32
}

extension Gallery {
    /// The registry entry for this page. See `Gallery`.
    static let statusProject = Gallery(
        name: "status-project",
        title: "Status view: which project?",
        size: CGSize(width: 620, height: 560),
        needsFocus: false,
        view: { app in AnyView(StatusProjectGallery(app: app)) }
    )
}
