import SwiftUI
import BloomCore

/// The window's archive question at each level it can speak at, side by side: the red has to
/// belong to the losses alone, and that is only visible with the quiet ones next to it.
///
/// The last one is long enough to scroll, and `--snapshot` leaves its body empty because
/// `ImageRenderer` does not draw a scroll view. `--snapshot-gallery` shows it.
struct ArchiveConfirmationGallery: View {
    private static let repo = Repo(name: "Plumage", path: "/tmp/plumage")

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.pane) {
            VStack(spacing: Metrics.pane) {
                sheet(Self.agentWithLosses)
                sheet(Self.routine)
            }
            VStack(spacing: Metrics.pane) {
                sheet(Self.ignoredOnly)
                sheet(Self.unanswered)
            }
            sheet(Self.longest)
        }
        .padding(Metrics.pane)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.surfaceSunken)
    }

    private func sheet(_ request: ArchiveRequest) -> some View {
        ArchiveConfirmationSheet(request: request, repo: Self.repo, onConfirm: { _ in }, onCancel: {})
            .fixedSize()
            .clipShape(RoundedRectangle(cornerRadius: Metrics.gutter))
    }

    private static func workspace(_ name: String) -> Workspace {
        Workspace(
            repoID: repo.id, name: name, branch: "bloom/fixture",
            path: "/tmp/bloom/fixture", baseBranch: "main"
        )
    }

    private static var agentWithLosses: ArchiveRequest {
        var request = ArchiveRequest(
            workspace: workspace("Generated header image"),
            report: WorkspaceSafetyReport(
                modifiedIgnoredFiles: [".env", ".env.testing", "storage/framework/testing/", "storage/logs/laravel.log"],
                detachedCommits: 2
            )
        )
        request.requester = .ownAgent
        request.reason = "The pull request is merged into staging and checked there, and this copy\u{2019}s databases are gone."
        return request
    }

    private static var routine: ArchiveRequest {
        ArchiveRequest(
            workspace: workspace("Fix the login redirect"), report: WorkspaceSafetyReport(),
            hazards: ArchiveHazards(isPullRequestMerged: true)
        )
    }

    private static var ignoredOnly: ArchiveRequest {
        var request = ArchiveRequest(
            workspace: workspace("Export invoices"),
            report: WorkspaceSafetyReport(modifiedIgnoredFiles: [".env"]),
            hazards: ArchiveHazards(isPullRequestMerged: true)
        )
        request.requester = .otherAgent
        return request
    }

    private static var unanswered: ArchiveRequest {
        ArchiveRequest(
            workspace: workspace("Speed up the search index"), report: WorkspaceSafetyReport(),
            problem: "Bloom could not check this workspace for unsaved work. Its folder is no longer on disk."
        )
    }

    private static var longest: ArchiveRequest {
        let paths = (1...6).map { "app/Http/Controllers/Billing/InvoiceController\($0).php" }
        var request = ArchiveRequest(
            workspace: workspace("Show me every technology used in this project and write a page about how each one is configured"),
            report: WorkspaceSafetyReport(
                hasUncommittedChanges: true, modifiedTrackedFiles: paths, stagedFiles: paths,
                untrackedFiles: paths, modifiedIgnoredFiles: paths, detachedCommits: 1
            ),
            hazards: ArchiveHazards(isAgentRunning: true, isDeletingBranch: true)
        )
        request.reason = String(
            String(repeating: "The owner asked for this branch to be dropped. ", count: 9)
                .prefix(ArchiveReason.maxLength)
        )
        return request
    }
}

extension Gallery {
    static let archiveConfirmation = Gallery(
        name: "archive-confirmation", title: "Archive confirmation",
        size: CGSize(width: 1600, height: 680), needsFocus: false,
        view: { _ in AnyView(ArchiveConfirmationGallery()) }
    )
}
