import Foundation
import BloomCore

/// Archiving a workspace, undoing that, reading what has been archived, and bringing one back.
///
/// One file because it is one promise, made in four places: **nothing is destroyed that exists
/// nowhere else.** `WorkspaceSafetyReport` decides whether that is true, `ArchiveHazards` and
/// `ArchiveRequest` in BloomCore turn the answer into a question worth asking, `offerUndo` puts
/// the archive back on Edit > Undo when it really can be taken back, and `restore` rebuilds the
/// worktree from the branch that kept the commits.
///
/// The optimistic half is the part to read carefully. The row leaves the sidebar before a single
/// byte moves, because the decision has already been taken and the disk work is seconds of a
/// window that otherwise looks broken, and the window leaves with it: `ArchiveNavigation` is that
/// one rule, asked here and never asked in reverse. `hideFromSidebar`, `stopHidingFromSidebar` and
/// `forgetWorkspace` live in `AppModel.swift`, next to the properties they are the only writer
/// of, and they are what this file reaches for instead of writing those lists itself.

/// An archive that stopped on its script, with everything needed to run it again without the
/// script. Carries the arguments rather than reading them back out of the model, for the reason
/// `confirmArchive` gives: a dismissal clears whatever the model was holding.
struct ScriptFailureRequest: Identifiable, Equatable {
    let id = UUID()
    let workspace: Workspace
    let deleteBranch: Bool?
    let force: Bool
    let report: WorkspaceSafetyReport?
    let hazards: ArchiveHazards
    let failure: ArchiveScriptFailure
    let reason: String?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension AppModel {

    /// Every archived workspace with what it still holds, and whether its branch is still here.
    ///
    /// The branch question is asked once per project rather than once per workspace: `branchExists`
    /// is a `git show-ref` per call, and a list of forty archived workspaces across three projects
    /// would be forty processes to answer a question three `for-each-ref` calls answer completely.
    ///
    /// Only the local half of the question is asked. `RestoreSource` is the full answer and needs a
    /// fetch per workspace, which is a network round trip a list cannot afford; a branch that is
    /// not here may still be on a remote, and `ArchiveDeletion.branchStanding` is careful to say
    /// that rather than claim the work is gone.
    func archiveCleanup() async -> ArchiveCleanup {
        guard let store, var footprints = try? await store.archivedFootprints() else {
            return ArchiveCleanup(footprints: [])
        }

        var localBranches: [RepoID: Set<String>] = [:]
        for repo in repos where footprints.contains(where: { $0.workspace.repoID == repo.id }) {
            guard let branches = try? await Git.branches(of: repo.path) else { continue }
            localBranches[repo.id] = Set(branches)
        }
        for index in footprints.indices {
            let workspace = footprints[index].workspace
            footprints[index].branchIsLocal = localBranches[workspace.repoID]?.contains(workspace.branch)
        }
        return ArchiveCleanup(footprints: footprints)
    }

    func databaseSize() async -> DatabaseSize? {
        guard let store else { return nil }
        return try? await store.databaseSize()
    }

    /// Destroys the records for archived workspaces, and forgets everything the window was holding
    /// about them.
    ///
    /// The selection is moved first. A window sitting on `.archived(id)` whose row has just been
    /// deleted would fall through `DetailColumn` to Home, which is the right answer to an
    /// impossible state and the wrong thing to do to somebody who is halfway through tidying up.
    /// The outcome rather than a count, because a refused write and an empty selection used to be
    /// the same `0` and the caller could not tell them apart to say so.
    @discardableResult
    func deleteArchived(_ ids: [WorkspaceID]) async -> ArchiveDeletionOutcome {
        guard let store, !ids.isEmpty else { return .deleted(0) }
        let removed: Int
        do {
            removed = try await store.deleteArchivedWorkspaces(ids: ids)
        } catch {
            return .refused(complaint: WorkspaceTrouble.complaint(about: error))
        }
        guard removed > 0 else { return .deleted(0) }

        // Home, which is where every unresolvable selection in this app lands, and which is also
        // the list the delete is now made from: its Archived chip. That is a round trip rather
        // than a fall back, and it is the right one. A window sitting on the record that has just
        // been destroyed has nowhere else to be, and the list it returns to is the one that no
        // longer has the row in it.
        if let open = selection.archivedWorkspaceID, ids.contains(open) {
            selection = .home
        }
        // Torn down rather than only dropped. Everything here was archived, and archiving stops
        // its agents, so in practice there is nothing left to stop; a model let go of while it
        // still holds a runner is a writer aimed at rows that have just been deleted, and that is
        // the shape of failure this whole path was fixed for.
        for id in ids {
            workspaceModels[id]?.teardown()
            workspaceModels[id] = nil
            forgetRetainedWorkspace(id)
        }
        invalidateArchived()
        return .deleted(removed)
    }

    /// Rewrites the database so the pages a delete freed go back to the filesystem. Slow on a
    /// large file and deliberately never automatic. See `Store.compactDatabase`.
    func compactDatabase() async {
        guard let store else { return }
        try? await store.compactDatabase()
    }

    /// The age choices for removing archived images, each with what it would give back. Empty
    /// when the store cannot be read, which hides the offer rather than showing zeros.
    func archivedImageCleanupOptions() async -> [ArchivedImageCleanup.Option] {
        guard let store, let weights = try? await store.archivedImageWeights() else { return [] }
        return ArchivedImageCleanup.options(weights, now: Date())
    }

    /// Strips the images, then compacts, because stripped pages only go back to the disk then.
    ///
    /// In batches, each its own call into the store, so a transcript being read or an agent
    /// writing gets a turn between them rather than waiting out the whole run. A failure stops
    /// the run, skips the compaction and says so: the batches before it are already stripped,
    /// and running again picks up where it stopped.
    func removeArchivedImages(_ option: ArchivedImageCleanup.Option) async {
        guard let store else { return }
        defer { invalidateArchived() }
        let batchSize = 50
        var rewritten = 0
        do {
            let ids = try await store.archivedImageMessageIDs(archivedBefore: option.cutoff(now: Date()))
            for start in stride(from: 0, to: ids.count, by: batchSize) {
                let batch = Array(ids[start..<min(start + batchSize, ids.count)])
                rewritten += try await store.stripImages(messageIDs: batch)
            }
        } catch {
            alert = BloomAlert(
                title: "Not every image was removed",
                message: WorkspaceTrouble.complaint(about: error)
            )
            return
        }
        // A compaction rewrites the whole file, so it waits for something to give back.
        guard rewritten > 0 else { return }
        do {
            try await store.compactDatabase()
        } catch {
            alert = BloomAlert(
                title: "The images were removed, but the database was not compacted",
                message: WorkspaceTrouble.complaint(about: error)
            )
        }
    }

    /// Archives when there is nothing to lose, and asks first when there is.
    ///
    /// Nothing is torn down before the decision: a refused archive used to take the workspace's
    /// shells and dev servers with it anyway, which is a strange thing to happen after being told
    /// the workspace was too valuable to remove.
    ///
    /// Whether an entry point asks even when there is nothing to lose is that entry point's own
    /// business, and `alwaysConfirm` is how it says so. Exactly one caller passes it: the sidebar
    /// row's hover archive button, which appears under the pointer unbidden and is the easiest
    /// way in the app to archive something by accident. The context menu, the Workspace menu, the
    /// keyboard shortcut and the merged pull request strip all leave it alone, because opening a
    /// menu or pressing a shortcut is already saying what you mean, and a confirmation with
    /// nothing to warn about is how a confirmation stops being read.
    ///
    /// It is a flag here rather than a second dialog at the call site, and that is deliberate.
    /// The row used to raise a compact "are you sure" of its own, so a workspace with real work
    /// in it produced two dialogs of different shapes for one decision: a small one that warned
    /// about nothing, then a large one listing what was at stake. One question, asked once, in
    /// one shape.
    ///
    /// A merged pull request needs no new logic and gets none. It already clears the commits
    /// through `isPullRequestMerged`, so what is left to stop an archive is an agent mid turn and
    /// work that exists nowhere but that directory. Neither is weakened for it.
    @discardableResult
    func archive(
        _ workspace: Workspace,
        deleteBranch: Bool? = nil,
        alwaysConfirm: Bool = false,
        allowsConfirmation: Bool = true,
        presentConfirmation: ((ArchiveRequest) -> Void)? = nil,
        confirmationSurvivesDeparture: Bool = false,
        reason: String? = nil
    ) async -> WorkspaceArchiveOutcome {
        guard let manager, let repo = repo(for: workspace) else {
            Log.archive.error(
                "asked to archive \(workspace.name, privacy: .public), but the app has no manager or no project for it"
            )
            return .refused("Bloom cannot archive this workspace because its project is unavailable.")
        }
        guard !isArchiving(workspace.id) else {
            return .refused("This workspace is already being archived. Check workspace_list shortly.")
        }

        var hazards = ArchiveHazards(
            isAgentRunning: isRunning(workspace) || isAwaitingPermission(workspace),
            isPullRequestMerged: isPullRequestMerged(workspace),
            // Resolved here rather than left as nil, because the confirmation has to say whether
            // the commits are at stake, and only the repository's settings know that when the
            // caller did not say.
            isDeletingBranch: deleteBranch ?? SettingsLoader.load(repo: repo.path).deleteBranchOnArchive
        )

        if alwaysConfirm, allowsConfirmation, presentConfirmation != nil {
            var request = ArchiveRequest(
                workspace: workspace, report: WorkspaceSafetyReport(),
                deleteBranch: deleteBranch, hazards: hazards
            )
            request.reason = reason
            request.isChecking = true
            offerArchiveConfirmation(request, present: presentConfirmation)
            return .confirmationRequired("Confirm this archive in Bloom.")
        }

        let report: WorkspaceSafetyReport
        do {
            report = try await manager.safetyReport(workspace: workspace, repo: repo)
        } catch {
            // Git could not answer, and not knowing what is at stake is not a licence to delete it.
            // The user still gets the choice, with the reason the check failed in front of them.
            //
            // Diagnosed rather than reported, and this is the worst of the four places that used
            // not to be: it is read while somebody is deciding whether to destroy a worktree, and
            // `error.readableMessage` on a `ShellError` put a git command line and an exit status
            // there. See `WorkspaceTrouble.archiving`.
            let trouble = await WorkspaceTrouble.archiving(
                error,
                workspace: workspace.name,
                path: workspace.path,
                baseBranch: workspace.baseBranch
            )
            var request = ArchiveRequest(
                workspace: workspace,
                report: WorkspaceSafetyReport(),
                deleteBranch: deleteBranch,
                problem: "Bloom could not check this workspace for unsaved work. \(trouble.sentence)",
                hazards: hazards
            )
            request.reason = reason
            if allowsConfirmation {
                offerArchiveConfirmation(request, present: presentConfirmation)
                return .confirmationRequired(archiveRefusal(request))
            }
            return .refused(archiveRefusal(request))
        }

        // A turn may have started while Git inspected the worktree.
        hazards.isAgentRunning = isRunning(workspace) || isAwaitingPermission(workspace)
        let isSafe = report.isSafeToDiscard(
            deletingBranch: hazards.isDeletingBranch,
            isPullRequestMerged: hazards.isPullRequestMerged
        )

        guard isSafe, !hazards.isAgentRunning, !alwaysConfirm else {
            var request = ArchiveRequest(
                workspace: workspace, report: report, deleteBranch: deleteBranch, hazards: hazards
            )
            request.reason = reason
            if allowsConfirmation {
                offerArchiveConfirmation(request, present: presentConfirmation)
                return .confirmationRequired(archiveRefusal(request))
            }
            return .refused(archiveRefusal(request))
        }

        return await performArchive(
            workspace,
            repo: repo,
            deleteBranch: deleteBranch,
            force: false,
            report: report,
            hazards: hazards,
            allowsConfirmation: allowsConfirmation,
            presentConfirmation: presentConfirmation,
            confirmationSurvivesDeparture: confirmationSurvivesDeparture,
            reason: reason
        )
    }

    /// A bridge review must not replace a question the owner has not answered. Check again in
    /// the callback because another archive can offer a confirmation while Git is inspecting this one.
    func archiveForBridge(
        _ workspace: Workspace, review: Bool, requester: ArchiveRequester, reason: String? = nil
    ) async -> WorkspaceArchiveOutcome {
        var offeredConfirmation = false
        let outcome = await archive(
            workspace, deleteBranch: false, allowsConfirmation: review,
            presentConfirmation: { [self] request in
                if pendingArchive == nil {
                    var request = request
                    request.requester = requester
                    pendingArchive = request
                    offeredConfirmation = true
                }
            },
            confirmationSurvivesDeparture: true,
            reason: reason
        )
        if case .confirmationRequired = outcome, !offeredConfirmation {
            return .refused("Another archive confirmation is open in Bloom. Answer it, then retry this archive.")
        }
        return outcome
    }

    /// Books an archive a workspace's own agent has asked for, to be run when its turn ends.
    ///
    /// Nothing at all happens here, and that is the point. The agent that called `workspace_archive`
    /// is inside the worktree, and `performArchive` stops a workspace's agents before git touches
    /// a file, so archiving now would kill the turn that is waiting for this answer and leave the
    /// tool result going nowhere. See `WorkspaceArchiveTool` for the rest of that argument.
    func bookArchiveForBridge(
        of workspace: Workspace, after sessionID: SessionID, review: Bool = false, reason: String? = nil
    ) -> WorkspaceArchiveOutcome {
        bookArchive(of: workspace.id, after: sessionID, review: review, reason: reason)
        Log.archive.info(
            "\(workspace.name, privacy: .public) is booked to be archived when its agent's turn ends"
        )
        return .requested
    }

    /// Runs a booked archive, now that the turn that asked for it has ended.
    ///
    /// The safety check is asked again, from scratch and with nothing excused. The first ask
    /// happened inside the tool call, minutes and a whole turn ago, and everything it looked at
    /// can have moved since: a crew member the agent started can still be running, the owner can
    /// have queued a message, and the agent's own last act can have been to leave the worktree
    /// dirty. See `WorkspaceArchiveSafety`.
    ///
    /// A refusal goes to the owner rather than to the caller, because there is no caller left to
    /// tell: the turn that asked has ended, and the tool told it in so many words that it would
    /// not hear the answer. A notice rather than an alert, because this is news about something
    /// the app did while nobody was watching and the workspace is still in the sidebar where they
    /// can archive it by hand.
    ///
    /// `wasStopped` is the owner pressing Stop, and it drops the booking rather than deferring it
    /// again. Somebody who has just stepped into a turn is not somebody whose worktree should
    /// disappear a second later, and a request that survived being overruled would go off at the
    /// end of whatever turn they typed next, which is further from the decision rather than nearer
    /// to it. They are told, because a request that quietly evaporates is one they would go on
    /// waiting for.
    func archiveIfRequested(
        _ workspace: Workspace, endedIn sessionID: SessionID, wasStopped: Bool = false
    ) async {
        guard let booking = takeArchiveBooking(of: workspace.id, endedIn: sessionID) else { return }
        guard let store else {
            refuseBookedArchive(of: workspace, because: "Bloom had no database to check it against.")
            return
        }

        if wasStopped {
            Log.archive.notice(
                "the booked archive of \(workspace.name, privacy: .public) was dropped: its turn was stopped by hand"
            )
            notice = BloomNotice(
                message: "\(workspace.name) had asked to be archived when its agent finished. You "
                    + "stopped that turn, so nothing was archived and the request is dropped."
            )
            return
        }

        if let objection = await WorkspaceArchiveSafety.objection(
            to: workspace, excusing: nil, store: store
        ) {
            refuseBookedArchive(of: workspace, because: objection)
            return
        }

        let outcome = await archiveForBridge(
            workspace, review: booking.review, requester: .ownAgent, reason: booking.reason
        )
        switch outcome {
        case .archived, .requested, .confirmationRequired:
            break
        case .refused(let reason):
            refuseBookedArchive(of: workspace, because: reason)
        }
    }

    /// Tells the owner a booked archive did not happen, and keeps saying it until they dismiss it.
    ///
    /// Waits for a dismissal because the agent promised the owner they would be told, and then its
    /// turn ended: nobody is watching at that moment by construction, so a banner that faded after
    /// a few seconds in the corner was a promise kept to an empty room. The workspace is still in
    /// the sidebar with whatever objected still true of it, which is something to act on later.
    private func refuseBookedArchive(of workspace: Workspace, because reason: String) {
        Log.archive.notice(
            "the booked archive of \(workspace.name, privacy: .public) was refused: \(reason, privacy: .public)"
        )
        notice = BloomNotice(
            message: "\(workspace.name) asked to be archived when its agent finished, and it was not. \(reason)",
            dismissal: .untilDismissed
        )
    }

    /// GitHub's verdict on this workspace's branch, from whichever of the two places has already
    /// asked: the open workspace's own model, or the store every sidebar row reads.
    ///
    /// Never asks itself. A merged pull request only ever makes this check more permissive, so a
    /// missing answer costs a confirmation rather than a workspace, and an archive that waited on
    /// the network before it could decide would be worse than the confirmation it saved.
    private func isPullRequestMerged(_ workspace: Workspace) -> Bool {
        let pullRequest = workspaceModels[workspace.id]?.pullRequest
            ?? WorkspacePullRequests.shared.pullRequest(for: workspace.id)
        return pullRequest?.isMerged ?? false
    }

    /// The user has seen exactly what would be destroyed and asked for it anyway.
    ///
    /// Takes the request as an argument, and that is the whole of the fix for an archive that did
    /// nothing at all. This used to read `pendingArchive` back out of the model, and by the time
    /// it ran there was nothing there to read: the confirmation's own dismissal writes `false`
    /// into the `isPresented` binding, `Binding.isPresent()` turns that into `pendingArchive =
    /// nil`, and the button's action is a `Task` that reaches the main actor about 270ms later,
    /// after the dismissal. The guard then failed and the method returned, silently, every single
    /// time. Pressing "Archive and lose that work" genuinely did nothing.
    ///
    /// So nothing here may depend on state a dismissal can clear. The value the dialog was built
    /// from is the value it acts on.
    func confirmArchive(
        _ request: ArchiveRequest,
        presentConfirmation: ((ArchiveRequest) -> Void)? = nil
    ) async {
        if pendingArchive?.id == request.id { pendingArchive = nil }
        guard let repo = repo(for: request.workspace) else {
            Log.archive.error(
                "confirmed the archive of \(request.workspace.name, privacy: .public), but its project is gone"
            )
            return
        }
        // A request that carries a problem has no report at all, only the reason git could not be
        // asked. Passing it on would let an empty report be read as "nothing was at stake".
        await performArchive(
            request.workspace,
            repo: repo,
            deleteBranch: request.deleteBranch,
            force: true,
            report: request.problem == nil && !request.isChecking ? request.report : nil,
            hazards: request.hazards,
            presentConfirmation: presentConfirmation,
            reason: request.reason
        )
    }

    /// Offers the way out of a failed archive script, or says so in an alert where nobody is
    /// sitting in front of a dialog (an archive an agent asked for).
    private func reportScriptFailure(
        _ error: WorkspaceError,
        workspace: Workspace,
        deleteBranch: Bool?,
        force: Bool,
        report: WorkspaceSafetyReport?,
        hazards: ArchiveHazards,
        allowsConfirmation: Bool,
        reason: String?
    ) -> WorkspaceArchiveOutcome {
        guard let failure = ArchiveScriptFailure(error, workspaceName: workspace.name) else {
            return .refused(error.readableMessage)
        }
        if allowsConfirmation {
            pendingScriptFailure = ScriptFailureRequest(
                workspace: workspace, deleteBranch: deleteBranch, force: force,
                report: report, hazards: hazards, failure: failure, reason: reason
            )
        } else {
            alert = BloomAlert(title: failure.title, message: failure.message)
        }
        return .refused("The archive script failed. Its worktree and branch were kept. Check Bloom's dialog for the script output.")
    }

    /// The owner has read the script's failure and archived without it. Takes the request as an
    /// argument for the reason `confirmArchive` does.
    func archiveAnyway(_ request: ScriptFailureRequest) async {
        await rerunArchive(request, skipArchiveScript: true)
    }

    /// Runs the script again, for a failure that was the machine's rather than the script's, such
    /// as Docker not running yet. A second failure raises the same dialog again.
    func retryArchive(_ request: ScriptFailureRequest) async {
        await rerunArchive(request, skipArchiveScript: false)
    }

    private func rerunArchive(_ request: ScriptFailureRequest, skipArchiveScript: Bool) async {
        guard let repo = repo(for: request.workspace) else { return }
        await performArchive(
            request.workspace,
            repo: repo,
            deleteBranch: request.deleteBranch,
            force: request.force,
            report: request.report,
            hazards: request.hazards,
            skipArchiveScript: skipArchiveScript,
            presentConfirmation: nil,
            reason: request.reason
        )
    }

    func checkArchive(_ request: ArchiveRequest) async -> ArchiveRequest {
        var checked = request
        guard let manager, let repo = repo(for: request.workspace) else {
            checked.isChecking = false
            checked.problem = "Bloom could not check this workspace because its project is unavailable."
            return checked
        }
        do {
            checked.report = try await manager.safetyReport(workspace: request.workspace, repo: repo)
        } catch {
            guard !Task.isCancelled else { return request }
            let trouble = await WorkspaceTrouble.archiving(
                error, workspace: request.workspace.name,
                path: request.workspace.path, baseBranch: request.workspace.baseBranch
            )
            checked.problem = "Bloom could not check this workspace for unsaved work. \(trouble.sentence)"
        }
        checked.hazards.isAgentRunning = isRunning(request.workspace) || isAwaitingPermission(request.workspace)
        checked.isChecking = false
        return checked
    }

    func cancelPendingArchive() {
        pendingArchive = nil
    }

    /// Keep repeat safety questions on the surface that started the archive.
    private func offerArchiveConfirmation(
        _ request: ArchiveRequest, present: ((ArchiveRequest) -> Void)?
    ) {
        if let present {
            present(request)
        } else {
            pendingArchive = request
        }
    }

    @discardableResult
    private func performArchive(
        _ workspace: Workspace,
        repo: Repo,
        deleteBranch: Bool?,
        force: Bool,
        report: WorkspaceSafetyReport?,
        hazards: ArchiveHazards,
        skipArchiveScript: Bool = false,
        allowsConfirmation: Bool = true,
        presentConfirmation: ((ArchiveRequest) -> Void)?,
        confirmationSurvivesDeparture: Bool = false,
        reason: String? = nil
    ) async -> WorkspaceArchiveOutcome {
        guard let manager else {
            Log.archive.error(
                "archiving \(workspace.name, privacy: .public) stopped before it began: no workspace manager"
            )
            return .refused("Bloom is still starting up. Try again in a moment.")
        }

        // The agents go first: they are the ones writing to the worktree that is about to be
        // removed, and `git worktree remove --force` unlinking files under a running agent is how
        // work gets corrupted rather than merely lost. The shells and dev servers only go once the
        // removal has actually happened, so a failing archive script does not cost the user their
        // terminals for nothing.
        //
        // This does mean an archive that the manager then refuses has already stopped the agent.
        // That trade is deliberate and it is the reason the archive script's failure message says
        // so rather than claiming the workspace is untouched. Moving the teardown after the
        // script would mean the script running while an agent still writes, which is worse.
        guard hideFromSidebar(workspace.id) else {
            return .refused("This workspace is already being archived. Check workspace_list shortly.")
        }
        // Read before the stop, which marks every one of them stopped. A running command never
        // asks for a confirmation, so the notice after is the only place it is mentioned.
        let stoppedCommands = workspaceModels[workspace.id]?.runningCommands ?? []
        workspaceModels[workspace.id]?.stopEverything()

        // Out of the sidebar now, before a single byte moves.
        //
        // Archiving used to show nothing at all until every last thing had finished: a safety
        // report over the whole worktree, an archive script, `git worktree remove` deleting a
        // `node_modules` file by file, a branch delete, and a reload. On a real project that is
        // seconds of a window that looks broken, and the report above is the reason people press
        // the button twice.
        //
        // None of that work decides anything the user has not already decided. The decision was
        // made before this method was called, so the row can go at once and the disk can catch
        // up. If the disk refuses, the `catch` below reloads from the store, where the row is
        // still active, and it comes back with the reason in front of it.
        //
        // **The window leaves with the row, and it leaves here.** It used to wait for git, so the
        // row vanished from the sidebar and the workspace it named went on filling the centre
        // column for another two or three seconds. Half of the optimism, which reads as a stuck
        // app: the one place that says what the window is about had already agreed the workspace
        // was gone.
        //
        // What was actually wrong with the first attempt at this was the way back, not the way
        // out: it also restored the old selection when the disk refused, and Home's `List` being
        // built and dismantled again while the inspector resized is the suspected trigger of the
        // macOS 27 crash. So the visit is no longer speculative in the only sense that matters.
        // Nothing below ever moves the window back. A refusal puts the row in the sidebar and the
        // reason in an alert, and leaves the window where it now is. See `ArchiveNavigation`.
        let departure = ArchiveNavigation.destination(leaving: selection, archiving: workspace.id)
        if let departure { selection = departure }

        var facts = archiveFacts(
            of: workspace, in: repo, skipArchiveScript: skipArchiveScript, reason: reason
        )
        do {
            try await manager.archive(
                workspace: workspace,
                repo: repo,
                deleteBranch: deleteBranch,
                force: force,
                isPullRequestMerged: hazards.isPullRequestMerged,
                skipArchiveScript: skipArchiveScript
            )
            // Asked again, and the same question, for a window that arrived back on this
            // workspace while git worked. Nothing in the app does that today, because the row is
            // out of `workspaces` for the whole of it and every way back in reads that list, but
            // the workspace really is gone by this line and a selection still pointing at it
            // would be pointing at a model about to be torn down. It reads the selection as it is
            // now rather than the one this method started with, so somebody who moved to another
            // workspace while the disk worked keeps it.
            if let home = ArchiveNavigation.destination(leaving: selection, archiving: workspace.id) {
                selection = home
            }
            // The worktree is gone from disk now. Its shells are sitting in a directory that no
            // longer exists and its dev servers are still holding their ports, and nothing else in
            // the app will ever come back for them.
            await TerminalSessionStore.shared.discard(workspaceID: workspace.id)
            workspaceModels[workspace.id]?.teardown()
            // Everything at once, and after the discard rather than before it. The store agrees
            // the workspace is archived by now, so the reload filter has nothing left to protect,
            // and holding it across one more await can only keep a row from flickering back.
            forgetWorkspace(workspace.id)
            // One more workspace is archived now, so anything holding the old answer is wrong.
            invalidateArchived()
            // A chat in another workspace that asked to hear when this one finished will not hear
            // it any other way now. See `WorkspaceDoneWatch`.
            await noteWorkspaceArchivedForWatchers(workspace.id)
            facts.branchKept = await Git.branchExists(workspace.branch, in: repo.path)
            facts.keptFolder = report?.preservedFolderPath
            await record(.archived(facts), in: workspace.id)
            await offerUndo(of: workspace, repo: repo, report: report)
            if let path = report?.preservedFolderPath {
                notice = BloomNotice(
                    message: ArchiveRequest.preservedFolderNotice(for: workspace, path: path),
                    dismissal: .untilDismissed
                )
            } else if let stopped = BackgroundWork.archived(workspace.name, stopping: stoppedCommands) {
                notice = BloomNotice(message: stopped)
            } else if let reason {
                notice = BloomNotice(message: ArchiveReason.notice(workspace: workspace.name, reason: reason))
            }
            Log.archive.info("archived \(workspace.name, privacy: .public)")
            return .archived
        } catch let error as WorkspaceError {
            await undoOptimisticArchive(workspace)
            switch error {
            case .archiveScriptFailed, .archiveScriptIncomplete:
                Log.archive.error(
                    "the archive script for \(workspace.name, privacy: .public) did not succeed, so nothing was removed"
                )
                return reportScriptFailure(
                    error, workspace: workspace, deleteBranch: deleteBranch, force: force,
                    report: report, hazards: hazards, allowsConfirmation: allowsConfirmation,
                    reason: reason
                )
            case .unsafeToArchive(let fresh):
                Log.archive.notice(
                    "\(workspace.name, privacy: .public) changed between the check and the archive, so it is being asked about again"
                )
                // Only reachable when the worktree changed between the check and the archive.
                //
                // The question goes back to the surface that asked it, unless the window has
                // already left the workspace, and then it cannot: the pull request strip that
                // raises this one is drawn in that workspace's own inspector, and a confirmation
                // handed to a view that went away with the selection is a question nobody is ever
                // shown. The window's dialog is exactly where a refusal with no control to
                // animate out of belongs, which is what `RootView` says it is for. Bridge review
                // presenters belong to the app model, so they survive the departure and must still
                // get the callback to avoid replacing another unanswered confirmation.
                var request = ArchiveRequest(
                    workspace: workspace, report: fresh, deleteBranch: deleteBranch, hazards: hazards
                )
                request.reason = reason
                if allowsConfirmation {
                    offerArchiveConfirmation(
                        request,
                        present: departure == nil || confirmationSurvivesDeparture ? presentConfirmation : nil
                    )
                    return .confirmationRequired(archiveRefusal(request))
                }
                return .refused(archiveRefusal(request))
            default:
                Log.archive.error(
                    "could not archive \(workspace.name, privacy: .public): \(error.readableMessage, privacy: .public)"
                )
                return .refused(await reportArchiveFailure(error, workspace: workspace))
            }
        } catch {
            await undoOptimisticArchive(workspace)
            Log.archive.error(
                "could not archive \(workspace.name, privacy: .public): \(error.readableMessage, privacy: .public)"
            )
            return .refused(await reportArchiveFailure(error, workspace: workspace))
        }
    }

    private func archiveRefusal(_ request: ArchiveRequest) -> String {
        if let problem = request.problem { return problem }
        let reasons = request.losses + request.notes
        guard !reasons.isEmpty else { return "Confirm this archive in Bloom." }
        return "Archiving would discard \(reasons.joined(separator: "; "))."
    }

    /// Diagnosed rather than reported, for both of the archive's catches.
    ///
    /// `error.readableMessage` used to be the message here, so a `ShellError` put "`git worktree
    /// remove ...` exited 128" in a modal and a refused row put "[UPDATE workspaces SET ...
    /// VALUES (?, ?, ?)]" in one. Neither said what to do. `WorkspaceTrouble.archiving` asks the
    /// worktree instead.
    private func reportArchiveFailure(_ error: any Error, workspace: Workspace) async -> String {
        let trouble = await WorkspaceTrouble.archiving(
            error,
            workspace: workspace.name,
            path: workspace.path,
            baseBranch: workspace.baseBranch
        )
        alert = BloomAlert(title: "Could not archive the workspace", message: trouble.sentence)
        return trouble.sentence
    }

    /// Puts a workspace back in the sidebar after the disk refused to let it go.
    ///
    /// The presentation is restored synchronously, then refreshed from the store. There must not
    /// be an await between removing the in-flight fallback and putting the row back: that would
    /// briefly remove the inspector and start another pane resize on a refused archive.
    ///
    /// **The row comes back and the selection does not.** Whoever was reading this workspace is
    /// on Home by now, because the archive took the window there the moment it took the row, and
    /// sending them back is the move that built and dismantled Home's `List` under a resizing
    /// inspector. The row in the sidebar and the alert saying why are what a refusal owes them.
    private func undoOptimisticArchive(_ workspace: Workspace) async {
        restoreToSidebar(workspace)
        await reload()
        // A user who navigated away while Git was working keeps their new selection.
    }

    /// Offers Edit > Undo for an archive that really can be taken back.
    ///
    /// The test is not "was this archive safe". `WorkspaceSafetyReport.isSafeToDiscard` also weighs
    /// the commits, because deleting the branch would strand them, and an archive that keeps the
    /// branch strands nothing: the branch holds the commits and the worktree is a checkout of it.
    /// What decides is `isRestorableFromBranch`, which asks only whether anything lived in that
    /// directory and nowhere else. The other two guards are about the same promise:
    ///
    /// - The branch is checked on disk rather than inferred from `deleteBranch`, which can also be
    ///   decided by the repository's settings file. A deleted branch takes the commits with it.
    /// - An archive script has already wound the workspace down, and Bloom has no idea what it
    ///   did. Rebuilding the checkout would hand back a workspace whose containers, databases and
    ///   ports are gone, which is not the workspace that was archived.
    ///
    /// A missing report means git could not be asked what was at stake, which is never a reason to
    /// claim there was nothing.
    private func offerUndo(
        of workspace: Workspace, repo: Repo, report: WorkspaceSafetyReport?
    ) async {
        guard let manager, undoManager != nil else { return }
        guard let report, report.isRestorableFromBranch else { return }
        guard SettingsLoader.load(repo: repo.path).archiveScript == nil else { return }
        guard await manager.canRestore(workspace: workspace, repo: repo) else { return }
        registerArchiveUndo(workspace, repo: repo)
    }

    private func registerArchiveUndo(_ workspace: Workspace, repo: Repo) {
        guard let undoManager else { return }
        // The handler runs on the main thread, from the Edit menu or Command+Z, so the isolation
        // is real rather than assumed away.
        undoManager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.beginRestore(of: workspace, repo: repo) }
        }
        // Named for the action being reversed, which is what every other Mac app puts after
        // "Undo". SwiftUI's stock Edit menu draws a fixed "Undo" title and only takes the enabled
        // state from the manager, so this currently shows up in `undoActionName` rather than in
        // the menu. Spelling it out anyway is what makes the menu title correct the moment that
        // group is replaced.
        undoManager.setActionName("Archive Workspace")
    }

    private func beginRestore(of workspace: Workspace, repo: Repo) {
        Task { await restore(workspace) }
    }

    /// Opens an archived workspace for reading.
    ///
    /// Reading and resuming are two different things and this is the first of them. Everything an
    /// archived workspace ever said is still in the database: the transcript, the sessions, what
    /// each turn cost. Only the worktree is gone. Before this there was no way to reach any of it
    /// once the undo had expired, so a workspace archived yesterday took its whole history out of
    /// the app while its branch sat on disk.
    ///
    /// The model is prepared here rather than in the selection setter, because an archived
    /// workspace is not in `workspaces` and the setter has nowhere to look it up.
    func openArchived(_ workspace: Workspace) {
        model(for: workspace)
        selection = .archived(workspace.id)
    }

    /// Opens whatever a workspace id points at, live or archived.
    ///
    /// The one entry point for "show me this workspace" from outside the window: the menu bar
    /// item, the Services item, a deep link and the capture harness all arrive here through
    /// `OpenWorkspaceNotification` or the URL handler. It used to set `.workspace(id)` whatever
    /// the id was, and an id that had since been archived resolved to no workspace, so the window fell
    /// back to Home. Now an archived id opens the reader instead of nothing.
    func open(workspaceID id: WorkspaceID, chatID: SessionID? = nil) async {
        let workspace: Workspace
        if let live = workspaces.first(where: { $0.id == id }) {
            workspace = live
        } else if let archived = await archivedWorkspaces().first(where: { $0.id == id }) {
            workspace = archived
        } else {
            alert = BloomAlert(
                title: "Workspace not found",
                message: "No workspace with that ID: \(id). It may have been deleted or belong to another copy of Bloom."
            )
            return
        }

        let model = model(for: workspace)
        if let chatID {
            // Read only this workspace's open chats. A global session lookup could select a chat
            // from another worktree, and setting activeSessionID alone misses chats in split tabs.
            await model.reloadSessions()
            if TabSet.tabbable(model.sessions).contains(chatID) {
                if workspace.state == .active {
                    let tabs = WorkspaceTabsStore.shared
                    tabs.reveal(.chat(chatID), in: model, focusing: true)
                    // The chat can also be the root of a split whose other pane held focus.
                    if let tab = tabs.selectedTab(in: model),
                       let pane = tabs.layout(of: tab).panes.first(where: { tabs.content(of: $0, in: tab) == .chat(chatID) }) {
                        tabs.focus(pane, in: tab, of: model)
                    }
                } else {
                    model.activeSessionID = chatID
                }
            } else {
                alert = BloomAlert(
                    title: "Chat not found",
                    message: "No open chat with ID \(chatID) in \(workspace.name). The workspace has been opened instead."
                )
            }
        }
        if workspace.state == .active {
            selection = .workspace(id)
        } else {
            openArchived(workspace)
        }
    }

    /// Where this workspace's branch still is. See `RestoreSource`.
    ///
    /// Asks the network, so it is called once by the screen that offers Restore rather than per
    /// redraw, and never from a body.
    func restoreSource(for workspace: Workspace) async -> RestoreSource? {
        guard let manager, let repo = repo(for: workspace) else { return nil }
        return await manager.restoreSource(workspace: workspace, repo: repo)
    }

    /// A restored worktree is a fresh checkout, so whatever the setup script installed is gone.
    /// Pressing Restore is the same consent creating a workspace gives to the script.
    ///
    /// The settings are read first because `runSetupAgain` offers nothing until a model has them.
    private func runSetupAfterRestore(_ workspace: Workspace) async {
        let restored = model(for: workspace)
        await restored.reloadSettings()
        restored.runSetupAgain()
    }

    /// Rebuilds the worktree and puts the workspace back in the sidebar.
    ///
    /// This is the second of the two things Restore could mean, and the one that can fail: a
    /// branch that is gone from this Mac and from the remote leaves nothing to build from. The
    /// refusal says so and the workspace stays where it is, still readable.
    ///
    /// No redo is registered when this arrives from Edit > Undo. Redo of an archive would delete
    /// a worktree from a menu item, with no safety report in front of it, which is the one thing
    /// this app is careful never to do.
    func restore(_ workspace: Workspace) async {
        switch await restoreWorkspaceForBridge(workspace) {
        case .restored:
            selection = .workspace(workspace.id)
        case .refused(let reason):
            alert = BloomAlert(title: "Could not bring \(workspace.name) back", message: reason)
        }
    }

    /// The bridge and Restore button share the rebuild. An MCP call must not move the window
    /// away from what the owner is reading, so only the button's caller selects the result.
    func restoreWorkspaceForBridge(_ workspace: Workspace) async -> WorkspaceRestoreToolOutcome {
        guard let manager, let store else {
            return .refused("Bloom is still starting up. Try again in a moment.")
        }
        guard !restoring.contains(workspace.id) else {
            return .refused("This workspace is already being restored. Check workspace_list shortly.")
        }
        restoring.insert(workspace.id)
        defer { restoring.remove(workspace.id) }

        let current: Workspace
        do {
            guard let found = try await store.workspace(id: workspace.id) else {
                return .refused("This workspace is no longer in Bloom. Refresh workspace_list.")
            }
            current = found
        } catch {
            return .refused("Bloom could not read this workspace. Try again shortly.")
        }
        guard current.state == .archived else {
            return .refused("This workspace is active already. Refresh workspace_list.")
        }
        guard let repo = repo(for: current) else {
            return .refused("Its project is no longer in Bloom, so there is no repository to cut a "
                + "worktree from. Add the project again and try once more.")
        }

        do {
            let outcome = try await manager.restore(workspace: current, repo: repo)
            // The other half of the pair: this workspace has left the archived list.
            invalidateArchived()
            // `.pending` is what a rebuilt worktree with a setup script to run is filed as.
            let setupRuns = outcome.workspace.setupState == .pending
            await record(
                .restored(
                    setupRuns: setupRuns,
                    relocatedTo: outcome.relocatedFrom == nil ? nil : outcome.workspace.path
                ),
                in: workspace.id
            )
            await reload()
            Log.archive.info("restored \(workspace.name, privacy: .public)")
            if setupRuns { await runSetupAfterRestore(outcome.workspace) }

            if let from = outcome.relocatedFrom {
                // The one notice that waits. Everything else here is news about something
                // that is now settled; this is a path the user has to go and look at, and it is
                // the only sentence anywhere that says where their worktree actually is.
                notice = BloomNotice(
                    message: "\(outcome.workspace.name) came back to a different place. "
                        + "Something else is at `\(from)`, so the worktree was rebuilt at "
                        + "`\(outcome.workspace.path)`.",
                    dismissal: .untilDismissed
                )
            }
            return .restored(path: outcome.workspace.path, relocatedFrom: outcome.relocatedFrom)
        } catch {
            Log.archive.error(
                "could not restore \(workspace.name, privacy: .public): \(error.readableMessage, privacy: .public)"
            )
            // Diagnosed rather than reported. A store error reaching here rendered its own SQL,
            // "message [UPDATE workspaces SET ... VALUES (?, ?, ?)]", and the likeliest git
            // failure, the branch being checked out in another worktree, arrived as an argv and
            // an exit status. See `WorkspaceTrouble.restoring`.
            let trouble = await WorkspaceTrouble.restoring(
                error,
                workspace: workspace.name,
                branch: workspace.branch,
                project: repo.name,
                projectPath: repo.path
            )
            return .refused(trouble.sentence)
        }
    }
}
