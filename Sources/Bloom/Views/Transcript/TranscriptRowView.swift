import SwiftUI
import BloomCore

/// One stored event, rendered.
///
/// The row decodes its own payload, and it does it here rather than up front. A session can hold
/// tens of thousands of rows and the enclosing `LazyVStack` only ever builds the handful on screen,
/// so decoding here is the difference between opening a long transcript instantly and parsing forty
/// megabytes of JSON before the first frame. Every decode goes through `TranscriptEventCache`, so a
/// row that is rebuilt on every streamed token still only parses once.
///
/// This view decides which kind of row it is and hands the decoded payload to the view that draws
/// it. Every kind except assistant prose, a user turn and an expanded row is exactly one line tall.
/// That is the whole design: an agent run reads as a list of actions, not a chat log.
struct TranscriptRowView: View, Equatable {
    /// A row redraws when what it holds changes, and not because the closure beside it is a new
    /// closure. Functions are never equal to one another, so without this SwiftUI has to assume
    /// every row differs from the one it drew a moment ago.
    ///
    /// **Written out field by field, and it must stay that way.** `lhs.row == rhs.row` is one
    /// character shorter and it compares `payload: Data` byte by byte, which in a real session is
    /// 1.6MB of JSON across 189 rows, on the main thread, on every layout pass. Dragging the
    /// sidebar divider runs a layout pass per frame, so the comparison that exists to avoid work
    /// was doing more work than the redraw it prevented. Both `Data.==` and
    /// `TranscriptRow.__derived_struct_equals` showed up on the drag path in a profile.
    ///
    /// What is compared instead is what identifies the row and what can change about it after it
    /// has been stored. `id` and `seq` name a persisted message, whose payload is written once and
    /// never rewritten. `resultPayload` arrives later, and its length is enough to see it arrive
    /// or grow without reading it. `isError` and `durationMS` are set at the same moment. The
    /// workspace is compared on the two fields a row actually reads, which are where its file
    /// chips open and which model they open into.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row.id == rhs.row.id
            && lhs.row.seq == rhs.row.seq
            && lhs.row.kind == rhs.row.kind
            && lhs.row.isError == rhs.row.isError
            && lhs.row.refusal == rhs.row.refusal
            && lhs.row.refusalReason == rhs.row.refusalReason
            && lhs.row.durationMS == rhs.row.durationMS
            && lhs.row.advisorUsage == rhs.row.advisorUsage
            && lhs.row.resultPayload?.count == rhs.row.resultPayload?.count
            && lhs.row.parentToolUseID == rhs.row.parentToolUseID
            && lhs.isExpanded == rhs.isExpanded
            && lhs.revealStage == rhs.revealStage
            && lhs.summariseTool == rhs.summariseTool
            && lhs.isNested == rhs.isNested
            && lhs.smoothMarkdownHandoff == rhs.smoothMarkdownHandoff
            && lhs.answerPart?.index == rhs.answerPart?.index
            && lhs.answerPart?.count == rhs.answerPart?.count
            && lhs.subagentActions == rhs.subagentActions
            && lhs.subagentHasRun == rhs.subagentHasRun
            && (lhs.responseCopyText != nil) == (rhs.responseCopyText != nil)
            && lhs.home == rhs.home
            // A question being answered has to redraw the row that asked it, and the decision is
            // the only thing about it that changes after it is stored.
            && lhs.row.permissionDecision == rhs.row.permissionDecision
            && lhs.row.permissionNote == rhs.row.permissionNote
            && lhs.projectName == rhs.projectName
            // Both are the list's answer about the message above this one, so neither is visible
            // in the row and both change without anything on the row changing.
    }

    var row: TranscriptRow
    /// Which worktree the row's paths are relative to, and where a file chip opens. Read by a user
    /// turn's attachment chips and by the file chips in a tool row, and constant for a whole
    /// transcript, so it is handed down rather than looked up per row.
    var home: TranscriptHome
    var isExpanded = false
    /// A call outside an opened activity group keeps its raw command in the detail behind a
    /// one-line summary. An explicitly opened group shows each call's original header.
    var summariseTool = false
    var isNested = false
    /// The newly saved reply replaces the live text currently on screen.
    var smoothMarkdownHandoff = false
    /// For a call that started a subagent, how many actions that subagent has taken, which the
    /// chat draws on this row instead of drawing the actions. See `TranscriptFold`.
    var subagentActions: Int?
    /// Whether any row is stored under this call, so its run can be opened after the roster has
    /// forgotten it. See `SubagentRunLink`.
    var subagentHasRun = false
    /// What an Agent call row opens, or nil where nothing can be opened, such as a subagent's own
    /// pane, whose rows are the run already.
    var runActions: SubagentRunActions?
    /// The completed response copied by the control beside this row, or nil for intermediate
    /// prose and prose that is still streaming.
    var responseCopyText: String?
    /// Set on the rows a long answer is cut into. The copy control stays where it is, on the first.
    var answerPart: AnswerPart?
    /// What the project is called, so a permission row can name where a rule would apply, or nil
    /// when there is no project behind this conversation. Handed down for the same reason `home`
    /// is: it is constant for a whole transcript.
    var projectName: String?
    /// How far a long sent message is revealed, kept by the list. See `SentTurnPreview`.
    var revealStage = 0
    var onReveal: ((Int) -> Void)?
    var onToggle: () -> Void = {}
    /// Answering a permission question. Never a user turn: it writes a control response that
    /// unblocks a turn already in flight.
    var onAnswer: (String, PermissionDecision) -> Void = { _, _ in }

    var body: some View {
        content
            .padding(.leading, isNested ? TranscriptLayout.nestIndent : 0)
            .overlay(alignment: .leading) {
                if isNested {
                    Rectangle()
                        .fill(Palette.border)
                        .frame(width: Metrics.hairline)
                        .padding(.leading, TranscriptLayout.inset)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch row.kind {
        case .user:
            // Read once for the row. It walks the stored request's content blocks and joins them,
            // and both branches below need it: the second used to reach it through `userTurn`, so
            // an ordinary bubble built the same string twice per pass.
            let typed = userText
            // A review turn first: its message is mostly scaffolding the reader never typed, so
            // it renders as the typed words plus a chip per comment. `split` is strict and
            // returns nil for everything else, which falls through to the ordinary bubble.
            //
            // Nothing is taken out for the instructions Bloom appends. They stay in the text and
            // the bubble draws each of them as a chip where it sits: see `SentTurn`, and the row
            // this used to hand a separate string to.
            if let review = ReviewTurn.split(typed) {
                UserTurnRowView(
                    text: review.message,
                    reviewChips: review.chips,
                    home: home,
                    sentAt: row.createdAt,
                    rewindSeq: row.seq,
                    // A row with no one to keep its stage, as in a subagent's thread, is drawn whole.
                    foldsLongText: onReveal != nil,
                    stage: revealStage,
                    onReveal: onReveal
                )
            } else {
                // Attachments reach the agent as paths in the prompt text, which is the only
                // reference every agent can follow, so this is the point where they are taken back
                // out of the sentence and handed to the row as files. `AttachmentTrailer.split`
                // returns the text untouched at the first thing that is not exactly the shape the
                // composer writes, so a message that merely talks about attached files is never
                // edited.
                let turn = AttachmentTrailer.split(typed)
                UserTurnRowView(
                    text: turn.body,
                    attachments: turn.paths,
                    home: home,
                    sentAt: row.createdAt,
                    rewindSeq: row.seq,
                    foldsLongText: onReveal != nil,
                    stage: revealStage,
                    onReveal: onReveal
                )
            }

        case .crew:
            // Decoded here rather than through `TranscriptEventCache`, which parses the agent
            // stream's own JSON and has no reading for this payload. A crew row is written once
            // and is a sentence rather than a turn's worth of blocks, so there is nothing here for
            // that cache to save.
            if let message = CrewMessage.decode(row.payload), !message.text.isEmpty {
                if message.event == .relayed {
                    WorkspaceMessageRowView(message: message)
                } else {
                    CrewMessageRowView(message: message)
                }
            }

        case .assistantText:
            if let text = answerPart?.text ?? assistantText, !text.isEmpty {
                ProseRowView(
                    text: text, part: answerPart,
                    copyText: answerPart?.isFirst == false ? nil : responseCopyText,
                    smoothMarkdownHandoff: smoothMarkdownHandoff, sentAt: row.createdAt
                )
            }

        case .thinking:
            if let text = thinkingText, !text.isEmpty {
                ThinkingRowView(text: text, isExpanded: isExpanded, onToggle: onToggle)
            }

        case .toolUse:
            if let use = toolUse {
                if let sent = sentWorkspaceMessage(use) {
                    WorkspaceMessageSentRowView(record: sent)
                } else if let media = successfulMediaRequest(use) {
                    MediaShowRowView(request: media, home: home)
                } else if let image = successfulCodexImageRequest(use) {
                    MediaShowRowView(
                        request: MediaShowRequest(path: image.path),
                        home: home,
                        source: .codexImageView
                    )
                } else if let plan = proposedPlan(use) {
                    PlanRowView(markdown: plan)
                } else {
                    let run = runLink(for: use)
                    ToolRowView(
                        use: use,
                        presentation: toolPresentation(use),
                        home: home,
                        result: toolResult,
                        isError: row.isError,
                        refusal: row.refusal,
                        refusalReason: row.refusalReason,
                        durationMS: row.durationMS,
                        subagentActions: subagentActions,
                        onOpenRun: run.open,
                        runUnavailable: run.isUnavailable,
                        isExpanded: isExpanded,
                        onToggle: onToggle
                    )
                }
            }

        case .toolResult:
            if let result = orphanResult {
                OrphanResultRowView(result: result)
            }

        case .permissionAsk:
            if let ask = permissionAsk {
                // A question is not a permission request, however it travels. See
                // `AgentQuestionCard` for what drawing it as one did.
                if AgentQuestionnaire.isQuestion(toolName: ask.toolName) {
                    AgentQuestionCard(
                        ask: ask,
                        decision: row.permissionDecision,
                        onAnswer: { onAnswer(ask.requestID, $0) }
                    )
                } else {
                    PermissionAskRowView(
                        ask: ask,
                        decision: row.permissionDecision,
                        note: row.permissionNote,
                        projectName: projectName,
                        onAnswer: { onAnswer(ask.requestID, $0) }
                    )
                }
            }

        case .error:
            AgentErrorRowView(
                exit: AgentExit.read(json),
                isExpanded: isExpanded,
                onToggle: onToggle
            )

        case .notice:
            if let note = ConversationNotResumed.sentence(fromNote: row.payload) {
                ConversationNotResumedRowView(sentence: note)
            } else if let lifecycle = WorkspaceLifecycleNote(payload: row.payload) {
                WorkspaceLifecycleRowView(note: lifecycle)
            } else {
                RateLimitRowView(payload: row.payload)
            }

        case .system:
            if let wake = backgroundWake {
                BackgroundWakeRowView(wake: wake)
            } else if let compaction {
                CompactionBoundaryRowView(compaction: compaction)
            }

        // A result row is a turn boundary, and the footer that renders it needs the rows around it,
        // so TranscriptView draws that one itself.
        case .result:
            EmptyView()
        }
    }

    /// For an Agent call, what its row offers: opening the run, or saying nothing of it was kept.
    /// Nothing at all for every other call. The decision is `SubagentRunLink`'s; this only asks.
    private func runLink(for use: AgentToolUse) -> (open: (() -> Void)?, isUnavailable: Bool) {
        guard let runActions, SubagentRunLink.isAgentCall(toolName: use.name) else { return (nil, false) }
        let isSettled = row.resultPayload != nil
        let hasRun = subagentHasRun
        let canOpen = SubagentRunLink.canOpen(
            toolUseID: row.refID, hasRecordedRows: hasRun, isSettled: isSettled, isLive: runActions.isLive
        )
        guard canOpen, let toolUseID = row.refID else { return (nil, true) }
        return ({ runActions.open(toolUseID, hasRun, isSettled) }, false)
    }

    // MARK: Decoding

    private var event: AgentEvent? {
        TranscriptEventCache.event(rowID: row.id, payload: row.payload)
    }

    private var json: JSONValue? {
        TranscriptEventCache.json(rowID: row.id, payload: row.payload)
    }

    private var assistantText: String? {
        guard case .assistantText(let block)? = event else { return nil }
        return block.text
    }

    private var thinkingText: String? {
        guard case .thinking(let block)? = event else { return nil }
        return block.text
    }

    private var toolUse: AgentToolUse? {
        guard case .toolUse(let use)? = event else { return nil }
        return use
    }

    private func toolPresentation(_ use: AgentToolUse) -> ToolPresentation {
        var presentation = TranscriptPresentationCache.presentation(
            rowID: row.id, use: use, worktree: home.worktree
        )
        let isOpenedMCP = isExpanded && MCPToolName(use.name) != nil
        if summariseTool && !isOpenedMCP, let label = TranscriptActivitySummary.singleCallLabel(
            use, isRunning: row.resultPayload == nil
        ) {
            presentation.label = label
            presentation.detail = ""
            presentation.detailLead = .none
            presentation.literal = nil
            presentation.chips = []
        }
        if let advisorUsage = row.advisorUsage {
            presentation.detail = advisorUsage.summary()
        }
        return presentation
    }

    /// A media call becomes content only after its successful result arrives. Before that it stays
    /// an ordinary pending tool row, and a refusal stays visible as the refusal it is.
    private func successfulMediaRequest(_ use: AgentToolUse) -> MediaShowRequest? {
        guard row.resultPayload != nil, !row.isError, row.refusal == nil else { return nil }
        return MediaShowRequest(use: use)
    }

    /// A `workspace_say` call that sent something, drawn as the message it sent.
    ///
    /// The name is checked before the result is decoded, so every other tool row pays one string
    /// comparison. Read from the result payload directly rather than through `toolResult`, which is
    /// only decoded for an open row, because this row is the message and is never opened. Nor is it
    /// counted into a turn's "N actions": see `WorkspaceSayRow`.
    private func sentWorkspaceMessage(_ use: AgentToolUse) -> WorkspaceSayRecord? {
        guard WorkspaceSayRecord.isWorkspaceSay(use.name),
              let payload = row.resultPayload, !row.isError, row.refusal == nil,
              case .toolResult(let result)? = TranscriptEventCache.event(rowID: row.id, payload: payload)
        else { return nil }
        return WorkspaceSayRecord(toolName: use.name, input: use.input, resultText: result.text)
    }

    /// A plan the agent proposed, drawn as the document it is. See `PlanRow`.
    ///
    /// The name is checked first, so every other tool row pays one string comparison. Codex's plan
    /// is its result, read from the payload directly for `sentWorkspaceMessage`'s reason: this row
    /// is never opened, so `toolResult` never decodes it.
    private func proposedPlan(_ use: AgentToolUse) -> String? {
        switch use.name {
        case PlanRow.claudeToolName:
            return PlanRow.markdown(of: use, resultText: nil)
        case PlanRow.codexToolName:
            var resultText: String?
            if let payload = row.resultPayload,
               case .toolResult(let result)? = TranscriptEventCache.event(rowID: row.id, payload: payload) {
                resultText = result.text
            }
            return PlanRow.markdown(of: use, resultText: resultText)
        default:
            return nil
        }
    }

    /// Codex's native image viewer is also deliberate visible content. Its absolute paths often
    /// point at `/tmp`, so it uses the narrower image-only resolver rather than the MCP resolver.
    private func successfulCodexImageRequest(_ use: AgentToolUse) -> CodexImageViewRequest? {
        guard row.resultPayload != nil, !row.isError, row.refusal == nil else { return nil }
        return CodexImageViewRequest(use: use)
    }

    /// A tool result whose call never made it into the transcript. Rare, but it must not vanish.
    private var orphanResult: AgentToolResult? {
        guard case .toolResult(let result)? = event else { return nil }
        return result
    }

    /// The question, decoded from the row that recorded it. Goes through the same cache as every
    /// other payload, so a row rebuilt on every streamed token still parses once.
    private var permissionAsk: PermissionAsk? {
        guard case .permissionAsk(let ask)? = event else { return nil }
        return ask
    }

    /// Asked of the bytes as well as the event, because rows stored before the summary was
    /// checked include notifications that opened nothing, and the sniff is what turns those away.
    private var backgroundWake: BackgroundWake? {
        guard BackgroundWake.isRow(kind: row.kind, payload: row.payload),
              case .subagent(.reported(let report))? = event else { return nil }
        return BackgroundWake(report)
    }

    /// The boundary that closes a compaction. Every one of these is drawn: a `compact_boundary`
    /// only exists because a compaction finished.
    private var compaction: ContextCompaction? {
        guard case .contextCompacted(let compaction)? = event else { return nil }
        return compaction
    }

    /// Only decoded once a row is open, because a tool result is the largest payload in the file.
    private var toolResult: AgentToolResult? {
        guard isExpanded, let payload = row.resultPayload,
              case .toolResult(let result)? = TranscriptEventCache.event(rowID: row.id, payload: payload)
        else { return nil }
        return result
    }

    /// A user turn is the line Bloom itself wrote to stdin, so it is read straight out of the
    /// stored request rather than through the event decoder, which only knows about tool results.
    private var userText: String {
        UserTurnPrompt.text(in: row.payload)
    }
}
