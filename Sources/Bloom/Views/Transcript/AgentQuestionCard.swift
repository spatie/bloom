import Observation
import SwiftUI
import BloomCore

/// The agent asking a question, drawn as the question rather than as a permission prompt.
///
/// `AskUserQuestion` reaches Bloom as a `can_use_tool` control request like any other tool, so
/// before this existed it was drawn by `PermissionAskRowView`: "The agent asked to use
/// AskUserQuestion", one Allow button, and the question and its options nowhere on screen. Allowing
/// sent the input back unedited, with no `answers` in it, and the agent reported that no answer
/// came back. The person had answered a permission prompt, which is not the same act at all.
///
/// So a question gets its own card, and answering it is `PermissionDecision.answer`, which is an
/// allow whose `updatedInput` carries the reply. See `AgentQuestionnaire`.
///
/// **Every question can be answered in words.** The tool's own contract promises the asker that the
/// host will offer an Other row, on the strength of which the asker is told not to write one. Bloom
/// is the host. Without it a question whose options all miss the point could only be denied, and a
/// denial reads to the agent as a refusal rather than as an answer.
struct AgentQuestionCard: View {
    var ask: PermissionAsk
    /// Nil while the question is open. Anything else and the controls are gone: a question answered
    /// twice would write into a pipe nobody is reading.
    var decision: String?
    var onAnswer: (PermissionDecision) -> Void = { _ in }

    /// The half-finished answer: what is ticked, what is typed, and which Other rows are open.
    ///
    /// **Not `@State`.** A transcript row cannot hold any: the table recycles one cell per row and
    /// replaces its root view, so a card that scrolls out of the visible rect and back, or that is
    /// on screen when the table reloads, loses everything held in the view. That is the bug this
    /// card had, and `AgentQuestionDraft` documents it in full.
    private var box: AgentQuestionDraftBox { AgentQuestionDraftStore.box(for: ask) }

    /// The questions whose Other row was opened by THIS drawing of the card, and the one thing that
    /// should still be lost when the cell is rebuilt. Now that the draft survives, an open Other row
    /// comes back on every rebuild and on every scroll back into view, and taking focus there would
    /// pull the keyboard out of the composer somebody is typing in. A rebuilt card gets a fresh
    /// empty set and so takes no focus.
    @State private var openedOther: Set<String> = []
    @FocusState private var otherFocus: String?
    @Environment(\.fontScale) private var fontScale
    /// Every run of words in the card, so one drag selects across the question and its options
    /// and Copy takes all of it. Losing it to a rebuilt cell loses a highlight, nothing more.
    @State private var selection = TranscriptTextSelection()

    /// The questions this card is about. See `AgentQuestionCache`, which is why asking for them
    /// six or eight times in one pass is not six or eight parses.
    private var questions: [AgentQuestion] { AgentQuestionCache.questions(in: ask) }

    private var isOpen: Bool { decision == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: TranscriptLayout.cardInset) {
            header

            ForEach(questions) { question in
                questionBlock(question)
            }

            if isOpen {
                actions
            } else {
                settledLine
            }
        }
        .environment(\.transcriptTextSelection, selection)
        .padding(TranscriptLayout.cardInset)
        .background(
            RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                .fill(isOpen ? Palette.questionWash : Palette.questionWashSettled)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                .strokeBorder(
                    isOpen ? Palette.questionBorder : Palette.border,
                    lineWidth: Metrics.outline
                )
        )
        .padding(.vertical, TranscriptLayout.tight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isOpen ? "The agent is asking a question" : "Question, answered")
        .task { applyCaptureStates() }
    }

    // MARK: Parts

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: TranscriptLayout.glyphGap) {
            Image(systemName: "questionmark.bubble.fill")
                .font(Typo.caption)
                .imageScale(.small)
                .foregroundStyle(isOpen ? Palette.accent : Palette.textTertiary)
                .accessibilityHidden(true)

            cardText(headerTitle, font: Typo.labelEmphasis, color: Palette.textPrimary)
        }
    }

    /// Past tense once settled, matching `PermissionAskRowView`: a card that still says "has a
    /// question" over dead controls reads as a card that is waiting.
    private var headerTitle: String {
        if questions.count > 1 {
            return isOpen
                ? "The agent has \(questions.count) questions"
                : "The agent asked \(questions.count) questions"
        }
        return isOpen ? "The agent has a question" : "The agent asked a question"
    }

    private func questionBlock(_ question: AgentQuestion) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacingWide) {
            VStack(alignment: .leading, spacing: Metrics.spacingSmall) {
                if !question.header.isEmpty {
                    cardText(
                        question.header.uppercased(),
                        font: Typo.micro,
                        color: isOpen ? Palette.accent : Palette.textTertiary,
                        tracking: Typo.microTracking
                    )
                }

                cardText(
                    question.question,
                    font: Typo.bodyEmphasis,
                    color: Palette.textPrimary,
                    separator: question.header.isEmpty ? "\n\n" : "\n"
                )

                // An instruction, so it goes when the controls it instructs go.
                if question.multiSelect, isOpen {
                    cardText(
                        "Choose as many as apply.",
                        font: Typo.caption,
                        color: Palette.textTertiary,
                        separator: "\n"
                    )
                }
            }

            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                ForEach(question.options) { option in
                    optionRow(question, option)
                }

                if question.allowsOther { otherRow(question) }
            }
        }
    }

    private func optionRow(_ question: AgentQuestion, _ option: AgentQuestion.Option) -> some View {
        let isChosen = box.draft.chosen[question.id]?.contains(option.label) ?? false

        let label = rowLabel(
            mark: markName(isChosen: isChosen, multiSelect: question.multiSelect),
            isChosen: isChosen,
            title: option.label,
            detail: option.description,
            onClick: isOpen ? { @MainActor in toggle(question, option.label) } : nil
        )

        return VStack(alignment: .leading, spacing: Metrics.spacingTight) {
            // Settled, there is nothing left to press, and a disabled button would also take the
            // selection away from the text inside it.
            Group {
                if isOpen {
                    Button {
                        toggle(question, option.label)
                    } label: {
                        label
                    }
                    .buttonStyle(
                        QuestionOptionStyle(
                            isChosen: isChosen,
                            isOpen: isOpen,
                            forcesHover: forcesHover(question, option)
                        )
                    )
                } else {
                    label.questionOptionPlate(isChosen ? Palette.selected : .clear)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(option.label)
            .accessibilityHint(option.description)
            .accessibilityAddTraits(isChosen ? [.isSelected] : [])

            // Shown only for the option it belongs to, and only once that option is the one being
            // considered: a column of mockups all at once is the thing a preview exists to avoid.
            // Outside the button, because a block inside a button's label can be neither selected
            // nor unfolded, and hanging at the option's own text column so it reads as part of it.
            if let preview = option.preview, isChosen {
                DetailCodeBlock(text: preview)
                    .padding(.leading, TranscriptLayout.optionTextIndent)
                    .padding(.trailing, Metrics.spacingWide)
                    .padding(.bottom, Metrics.spacingSmall)
            }
        }
    }

    /// One option as one object: the mark in its own column, the label carrying the weight, and
    /// the description a clear step under it rather than a second line of the same voice.
    ///
    /// The words are AppKit text, so a drag selects part of them as it would anywhere in the
    /// transcript, and a click that selects nothing still ticks the option through `onClick`.
    private func rowLabel(
        mark: String, isChosen: Bool, title: String, detail: String, onClick: (@MainActor () -> Void)?
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: TranscriptLayout.glyphGap) {
            markView(mark, isChosen: isChosen)

            VStack(alignment: .leading, spacing: Metrics.spacingTight) {
                cardText(
                    title,
                    font: Typo.labelEmphasis,
                    color: isOpen ? Palette.textPrimary : Palette.textSecondary,
                    copyPrefix: Self.copyMark(isChosen: isChosen),
                    onClick: onClick
                )

                if !detail.isEmpty {
                    cardText(
                        detail,
                        font: Typo.caption,
                        color: isOpen ? Palette.textSecondary : Palette.textTertiary,
                        separator: "\n",
                        onClick: onClick
                    )
                }
            }
        }
    }

    /// A run of the card's words as AppKit text joined to the card's selection. `separator` is
    /// what Copy puts before it when the selection starts in an earlier run.
    private func cardText(
        _ string: String,
        font: ScaledFont,
        color: Color,
        tracking: CGFloat = 0,
        separator: String = "\n\n",
        copyPrefix: String = "",
        onClick: (@MainActor () -> Void)? = nil
    ) -> some View {
        let text = NSAttributedString(string: string, attributes: [
            .font: font.resolvedNSFont(scale: fontScale),
            .foregroundColor: NSColor(color),
            .kern: tracking,
        ])
        let baseline = TranscriptTextView.firstBaseline(of: text)
        return TranscriptTextView(
            text: text,
            linkColor: Palette.linkNSColor,
            copyPrefix: copyPrefix,
            copySeparatorBefore: separator,
            onPlainClick: onClick
        )
            // A native text view supplies no SwiftUI baseline for the mark beside it.
            .alignmentGuide(.firstTextBaseline) { _ in baseline }
    }

    /// The mark in a fixed column, so the labels line up down the card whatever shape each mark
    /// is, and at reading size rather than glyph size: it is the whole affordance of the row.
    private func markView(_ name: String, isChosen: Bool) -> some View {
        Image(systemName: name)
            .font(Typo.body)
            .foregroundStyle(markColour(isChosen: isChosen))
            .frame(width: TranscriptLayout.glyphWidth)
            .accessibilityHidden(true)
    }

    private func markColour(isChosen: Bool) -> Color {
        if isChosen { return Palette.accent }
        return isOpen ? Palette.textSecondary : Palette.textTertiary
    }

    /// The free text row every question gets. See the head of this file for why.
    @ViewBuilder
    private func otherRow(_ question: AgentQuestion) -> some View {
        if question.options.isEmpty || box.draft.isWritingOther.contains(question.id) {
            HStack(alignment: .firstTextBaseline, spacing: TranscriptLayout.glyphGap) {
                // Drawn chosen: the words being typed are the selection.
                markView(
                    markName(isChosen: true, multiSelect: question.multiSelect),
                    isChosen: true
                )

                let answer = Binding(
                        get: { box.draft.other[question.id] ?? "" },
                        set: { box.draft.other[question.id] = $0 }
                )
                // Once answered the words are drawn as text rather than as a disabled field,
                // because a disabled field greys its contents down to placeholder grey and the
                // one thing the person wrote read as the one thing they had not.
                if !isOpen, !question.isSecret {
                    cardText(
                        answer.wrappedValue,
                        font: Typo.label,
                        color: Palette.textPrimary,
                        copyPrefix: Self.copyMark(isChosen: true)
                    )
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Group {
                        if question.isSecret {
                            SecureField("Your answer", text: answer)
                        } else {
                            TextField("Your answer", text: answer, axis: .vertical)
                                .shiftReturnInsertsLineBreak()
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .font(Typo.label)
                    .lineLimit(1...4)
                    .focused($otherFocus, equals: question.id)
                    .disabled(!isOpen)
                    // Focus moves here when the row appears, but only when it was this drawing of the
                    // card that asked for it. See `openedOther`.
                    //
                    // One turn late, because a click on the word Other lands in its text view,
                    // which takes the keyboard and then leaves the window with the row it was in.
                    // Focus set in the same turn was lost to that departure, the window was left
                    // holding the keyboard, and the first key typed went to the composer through
                    // `TypeToComposer`. `QuestionFocusProbe` is that click.
                    .task {
                        guard openedOther.contains(question.id) else { return }
                        await Task.yield()
                        otherFocus = question.id
                    }
                    // Return sends, because the field is the last thing anybody touches before the
                    // answer goes and reaching for the mouse to finish a sentence is not how a Mac
                    // works. "Send answer" carries `.defaultAction`, but this field is on a vertical
                    // axis so that a long answer wraps, and a vertical `TextField` takes Return for a
                    // newline before the default button ever sees it. Shift-Return makes one,
                    // which is the pairing every composer in this app already uses
                    // (`shiftReturnInsertsLineBreak`).
                    .onKeyPress(keys: [.return]) { press in
                        guard press.modifiers.isEmpty, isComplete else { return .ignored }
                        send()
                        return .handled
                    }
                }
            }
            .padding(.vertical, Metrics.spacing)
            .padding(.horizontal, Metrics.spacingWide)
            // Command-Backspace is delete-to-start-of-line in a text box, and the menu bar had it
            // for Archive Workspace. See `FocusedValues.isTypingProse`.
            .focusedValue(\.isTypingProse, otherFocus != nil)
        } else if isOpen {
            Button {
                openOther(question)
            } label: {
                rowLabel(
                    mark: markName(isChosen: false, multiSelect: question.multiSelect),
                    isChosen: false,
                    title: AgentQuestionnaire.otherLabel,
                    detail: "Answer in your own words.",
                    onClick: { openOther(question) }
                )
            }
            .buttonStyle(QuestionOptionStyle(isChosen: false, isOpen: true))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(AgentQuestionnaire.otherLabel)
            .accessibilityHint("Answer in your own words.")
        }
    }

    private var actions: some View {
        HStack(spacing: TranscriptLayout.tight) {
            Button("Send answer") { send() }
                .buttonStyle(.borderedProminent)
                // The shared system control accent for a primary action.
                .tint(Palette.controlAccent)
                .keyboardShortcut(.defaultAction)
                .disabled(!isComplete)

            Spacer(minLength: 0)

            // Not "Deny". Nothing is being refused: the agent asked and is being told to decide for
            // itself, which is a different sentence and produces a different answer.
            Button("Let the agent decide") {
                onAnswer(.deny(message: Self.skipMessage, endsTurn: false))
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.small)
    }

    /// What a settled card says instead of its buttons. The tick is the one accent left on it:
    /// enough to say the question was really answered, without the card still asking for the eye.
    private var settledLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: TranscriptLayout.glyphGap) {
            if decision == "answered" {
                Image(systemName: "checkmark.circle.fill")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.accent)
                    .accessibilityHidden(true)
            }

            cardText(settledText, font: Typo.caption, color: Palette.textSecondary)
        }
    }

    private var settledText: String {
        let decision = decision ?? ""
        // The three ways a question dies unanswered, in the words the permission card uses for
        // them: a card that says "Answered." over a question nobody answered is a small lie.
        let unanswered = PermissionAskOutcome.summary(decision)
        if !unanswered.isEmpty { return unanswered }
        return decision == "answered" ? "Answered." : "The agent was asked to decide for itself."
    }

    // MARK: Answering

    /// Written to the model rather than to a person: it is handed straight back as the tool result,
    /// and it has to leave the agent able to carry on rather than stopped waiting for a person.
    private static let skipMessage =
        "No answer was given. Choose whichever option you judge best, say which you chose and why, "
            + "and carry on without asking again."

    private var isComplete: Bool {
        box.draft.isComplete(questions)
    }

    /// What each question would be answered with, as the protocol files it: one string per
    /// question, keyed by the question's own text. The rule itself is in the core, where a test
    /// can reach it.
    private var answers: [String: String] {
        box.draft.answers(to: questions)
    }

    private func send() {
        guard isComplete else { return }
        onAnswer(.answer(input: AgentQuestionnaire.answered(ask.input, answers: answers)))
    }

    private func openOther(_ question: AgentQuestion) {
        // Recorded before the draft, because it is what tells the row that appears next that this
        // card is the one to take focus.
        openedOther.insert(question.id)
        box.draft.writeOther(on: question)
    }

    private func toggle(_ question: AgentQuestion, _ label: String) {
        box.draft.toggle(label, on: question)
    }

    /// What a copied option starts with, so pasted text still says which were ticked.
    private static func copyMark(isChosen: Bool) -> String {
        isChosen ? "[x] " : "[ ] "
    }

    /// A circle for one of many, a square for any of many. The shapes AppKit uses for a radio
    /// button and a checkbox, which is what these are.
    private func markName(isChosen: Bool, multiSelect: Bool) -> String {
        if multiSelect {
            return isChosen ? "checkmark.square.fill" : "square"
        }
        return isChosen ? "largecircle.fill.circle" : "circle"
    }

    // MARK: Capture states

    /// Capture affordance: `--question-states` ticks the first option of every question and holds
    /// a hover on the second, so the chosen and hovered plates can be photographed. The pointer
    /// cannot be scripted across the user's own screen and `@State` cannot be seeded from the
    /// database, so without this the two states that make the rows read as controls could only be
    /// judged by asking a human to hover. Debug builds only, the same argument as `--running`.
    #if DEBUG
    private static let forcesStates = CommandLine.arguments.contains("--question-states")
    #endif

    private func applyCaptureStates() {
        #if DEBUG
        guard Self.forcesStates, isOpen else { return }
        for question in questions {
            if let first = question.options.first {
                box.draft.chosen[question.id] = [first.label]
            }
        }
        #endif
    }

    private func forcesHover(_ question: AgentQuestion, _ option: AgentQuestion.Option) -> Bool {
        #if DEBUG
        return Self.forcesStates && isOpen && question.options.firstIndex(of: option) == 1
        #else
        return false
        #endif
    }
}

// MARK: - Row chrome

/// The plate under an option row: hover, press, chosen, in the window's own vocabulary.
///
/// Selection is `Palette.selected`, the quiet grey every unfocused list in the window uses, with
/// the accent kept for the mark: an accent-washed row here sat inches from the accent-washed card
/// behind it and the two tints fought. A press paints the same plate the choice will leave, so
/// the button announces its result rather than a darker version of itself.
private struct QuestionOptionStyle: ButtonStyle {
    var isChosen: Bool
    var isOpen: Bool
    var forcesHover: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        Plate(
            configuration: configuration,
            isChosen: isChosen,
            isOpen: isOpen,
            forcesHover: forcesHover
        )
    }

    /// A view of its own rather than the style drawing directly, because hover is per row state
    /// and a `ButtonStyle` has nowhere to keep any.
    private struct Plate: View {
        let configuration: Configuration
        var isChosen: Bool
        var isOpen: Bool

        @State private var isHovered: Bool
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        init(configuration: Configuration, isChosen: Bool, isOpen: Bool, forcesHover: Bool) {
            self.configuration = configuration
            self.isChosen = isChosen
            self.isOpen = isOpen
            _isHovered = State(initialValue: forcesHover)
        }

        var body: some View {
            configuration.label
                .questionOptionPlate(fill)
                .contentShape(RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous))
                .animation(reduceMotion ? nil : Motion.hover, value: isHovered)
                .onHover { isHovered = $0 }
        }

        private var fill: Color {
            if isChosen || (isOpen && configuration.isPressed) { return Palette.selected }
            if isOpen, isHovered { return Palette.hover }
            return .clear
        }
    }
}

private extension View {
    /// The option row's padding and plate, shared by the button and by the settled, selectable row.
    func questionOptionPlate(_ fill: Color) -> some View {
        padding(.vertical, Metrics.spacing)
            .padding(.horizontal, Metrics.spacingWide)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Metrics.corner, style: .continuous)
                    .fill(fill)
            )
    }
}

/// The questions inside an ask, parsed once per request rather than once per read.
///
/// `AgentQuestionnaire.questions(in:)` walks the tool input and builds a question and its options
/// out of it, and the card asks for the answer from `body`, from its header, from the completeness
/// check, from the answers it would send and from the debug capture: six to eight reads in a pass.
/// The card also reads its half-finished answer on every pass, so typing a word into an Other row
/// re-runs all of them per keystroke.
///
/// Keyed through `askKey(_:)`, on the input that the agent sent once and that nothing rewrites.
@MainActor
private enum AgentQuestionCache {
    /// A transcript holds few of these, and a card that has scrolled away can afford to parse
    /// again if it comes back after a hundred others.
    private static let values: NSCache<NSString, AgentQuestionsBox> = {
        let cache = NSCache<NSString, AgentQuestionsBox>()
        cache.countLimit = 64
        return cache
    }()

    static func questions(in ask: PermissionAsk) -> [AgentQuestion] {
        let key = askKey(ask) as NSString
        if let cached = values.object(forKey: key) { return cached.value }

        let value = AgentQuestionnaire.questions(in: ask.input)
        values.setObject(AgentQuestionsBox(value), forKey: key)
        return value
    }
}

/// `NSCache` cannot hold a value type. See `TranscriptEventCache`, which keeps its boxes beside it
/// for the same reason.
private final class AgentQuestionsBox {
    let value: [AgentQuestion]

    init(_ value: [AgentQuestion]) { self.value = value }
}

/// The key one ask is filed under, spelled once so the two stores below cannot disagree about it.
///
/// The request id and the call it is about: what the CLI uses to identify one control request, and
/// what an answer is posted back against. Both halves, because a request id is only promised to be
/// unique within the session that issued it and a window holds several sessions at once, where a
/// `tool_use` id is minted per call. The separator is a character no id can hold, so two pairs
/// cannot be spelled the same way round.
private func askKey(_ ask: PermissionAsk) -> String {
    "\(ask.requestID)\u{1}\(ask.toolUseID)"
}

/// Where a card's half-finished answer lives, because the card cannot hold it.
///
/// A transcript row is an `NSTableView` cell fetched under one shared identifier, so a row leaving
/// the visible rect hands its cell to another row, and the cell replaces its hosting view's root
/// view whenever the content key or the generation moves. That throws away the `@State` of what was
/// in it, and while a session streams it happens constantly: the card scrolls out and back, the
/// table reloads for a replaced session, the row environment moves. Ticks and typed words were
/// being wiped out from under somebody answering a four question card. See `AgentQuestionDraft`.
///
/// One box per ask rather than one dictionary of drafts, because the box is `@Observable`: a
/// keystroke in one card's Other row invalidates that card and nothing else on screen.
@MainActor
private enum AgentQuestionDraftStore {
    /// Bounded, and evicted in the order the keys arrived. Not an `NSCache` like the parse cache
    /// beside it, because that purges whenever it likes and what it would purge here is somebody's
    /// unsent answer. What an eviction costs is a settled card, sixty-four asks back, drawing its
    /// ticks again as unticked; a card being answered is one of the newest keys here, so it is
    /// never what goes.
    private static let limit = 64

    private static var boxes: [String: AgentQuestionDraftBox] = [:]
    private static var order: [String] = []

    static func box(for ask: PermissionAsk) -> AgentQuestionDraftBox {
        let key = askKey(ask)

        if let box = boxes[key] { return box }

        let box = AgentQuestionDraftBox()
        boxes[key] = box
        order.append(key)

        while order.count > limit {
            boxes.removeValue(forKey: order.removeFirst())
        }

        return box
    }
}

/// One ask's draft, in a reference type so every rebuild of the card gets the same one back.
@MainActor
@Observable
private final class AgentQuestionDraftBox {
    var draft = AgentQuestionDraft()
}
