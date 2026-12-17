import Foundation

/// What the owner is told once an archive has gone through, or nil when there is nothing to add to
/// the row leaving the sidebar.
///
/// One notice at most, led by the fact with the most to act on: a folder still on disk, then the
/// commands that were stopped, then the bare archive. The reason an agent gave is added to
/// whichever of them is shown, because it answers a different question from all three and an
/// archive the owner did not ask for needs the answer every time.
public enum ArchiveNotice {
    public static func notice(
        for workspace: Workspace, keptFolder: String?, stopping commands: [Subagent], reason: String?
    ) -> BloomNotice? {
        let suffix = reason.map { " " + ArchiveReason.sentence($0) } ?? ""
        if let keptFolder {
            // The path is something to go and look at later, so this one waits to be dismissed.
            return BloomNotice(
                message: ArchiveRequest.preservedFolderNotice(for: workspace, path: keptFolder) + suffix,
                dismissal: .untilDismissed
            )
        }
        if let stopped = BackgroundWork.archived(workspace.name, stopping: commands) {
            return BloomNotice(message: stopped + suffix)
        }
        guard reason != nil else { return nil }
        return BloomNotice(message: "\(workspace.name) was archived at an agent's request." + suffix)
    }
}
