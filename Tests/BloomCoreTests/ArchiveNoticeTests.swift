import Foundation
import Testing
@testable import BloomCore

/// The notice after an archive, which reported a kept folder or a stopped command and dropped the
/// reason the agent gave, although the tool promises the owner will be shown it.
@Suite("Archive notice")
struct ArchiveNoticeTests {
    private let workspace = Workspace(
        repoID: .new(), name: "Docs", branch: "docs", path: "/tmp/docs", baseBranch: "main"
    )
    private let server = Subagent(
        id: SubagentID("serve"), description: "Serve the app", taskType: "local_bash",
        state: .running, startedAt: Date(timeIntervalSince1970: 0)
    )
    private let reason = "The pull request is merged"
    private let shownReason = "Reason given by the agent that asked: The pull request is merged."

    @Test("an archive with nothing to report says nothing")
    func nothingToReport() {
        #expect(ArchiveNotice.notice(for: workspace, keptFolder: nil, stopping: [], reason: nil) == nil)
    }

    @Test("a reason on its own is reported with the archive")
    func reasonAlone() throws {
        let notice = try #require(
            ArchiveNotice.notice(for: workspace, keptFolder: nil, stopping: [], reason: reason)
        )
        #expect(notice.message == "Docs was archived at an agent's request. \(shownReason)")
        #expect(notice.dismissal == .afterReading)
    }

    @Test("stopped commands are named, then the reason")
    func stoppedCommands() throws {
        let stopped = "Docs was archived. It stopped a background command: Serve the app."
        let silent = try #require(
            ArchiveNotice.notice(for: workspace, keptFolder: nil, stopping: [server], reason: nil)
        )
        #expect(silent.message == stopped)

        let explained = try #require(
            ArchiveNotice.notice(for: workspace, keptFolder: nil, stopping: [server], reason: reason)
        )
        #expect(explained.message == "\(stopped) \(shownReason)")
        #expect(explained.dismissal == .afterReading)
    }

    @Test("a kept folder is reported, then the reason, and both wait to be dismissed")
    func keptFolder() throws {
        let kept = ArchiveRequest.preservedFolderNotice(for: workspace, path: workspace.path)
        let silent = try #require(
            ArchiveNotice.notice(for: workspace, keptFolder: workspace.path, stopping: [server], reason: nil)
        )
        #expect(silent.message == kept)

        let explained = try #require(
            ArchiveNotice.notice(for: workspace, keptFolder: workspace.path, stopping: [server], reason: reason)
        )
        #expect(explained.message == "\(kept) \(shownReason)")
        #expect(explained.dismissal == .untilDismissed)
        #expect(explained.text.fact.map(\.text).joined() == "Docs was archived.")
    }
}
