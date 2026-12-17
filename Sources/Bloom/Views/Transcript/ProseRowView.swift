import BloomCore
import SwiftUI

/// One part of a long answer cut into rows. See `TranscriptAnswerParts`.
struct AnswerPart: Equatable {
    var text: String
    var index: Int
    var count: Int

    var isFirst: Bool { index == 0 }
    var isLast: Bool { index == count - 1 }
}

/// Shared by live and saved messages so their boundaries do not move when streaming finishes.
struct ProseRowView: View {
    var text: String
    var isStreaming = false
    /// The part of a long answer this row draws, which sits as close to its neighbours as blocks do.
    var part: AnswerPart?
    /// Present only on the response that closes a completed turn.
    var copyText: String?
    var smoothMarkdownHandoff = false
    /// When the answer was stored, shown beside the copy slot on hover. Nil on streaming prose.
    var sentAt: Date?
    /// A gallery can show the hover state without sending pointer events.
    var previewsHover = false
    @State private var isHovered = false
    @State private var markdownReady = false
    @State private var markdownSettled = false
    @State private var rowWidth: CGFloat = 0
    @State private var timeWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let copyButtonSize: CGFloat = 18
    /// The copy button's column and the gap before it, which the time sits to the left of.
    private static let copySlot = MessageTimeLabel.height + TranscriptLayout.block

    /// The time is drawn right of the text column and never over it, so a pane too narrow to leave
    /// it that room shows none. Covering the end of a line was the alternative.
    private var timeFits: Bool {
        reservesTimeRow || rowWidth - Self.copySlot - timeWidth >= chatMeasures.prose + TranscriptLayout.block
    }

    private var reservesTimeRow: Bool {
        sentAt != nil && (MarkdownPrime.blocks(of: text).first?.needsFullChatColumn == true || !chatMeasures.prose.isFinite)
    }
    private var hovered: Bool { isHovered || previewsHover }

    @Environment(\.chatMeasures) private var chatMeasures

    var body: some View {
        prose
            .font(Typo.body)
            .proseLeading()
            .textSelection(.enabled)
            .environment(\.markdownProseMeasure, chatMeasures.prose)
            // Metadata keeps a separate line above a leading fence/table, since those
            // blocks can use the space the timestamp used to borrow beside prose.
            .padding(.top, reservesTimeRow ? MessageTimeLabel.height + TranscriptLayout.block : 0)
            .frame(maxWidth: .infinity, minHeight: Self.copyButtonSize, alignment: .topLeading)
            // A margin and not an `HStack`, which would measure the whole answer at no width and at
            // any width first. Kept while streaming and on intermediate prose, so completion reveals
            // a control without narrowing the response and changing its line breaks.
            .padding(.trailing, Self.copyButtonSize + TranscriptLayout.block)
            .overlay(alignment: .topTrailing) {
                if let copyText, !copyText.isEmpty {
                    CopyButton(
                        text: copyText,
                        title: "Copy this answer",
                        isVisible: hovered,
                        size: Self.copyButtonSize,
                        imageScale: .small
                    )
                    .frame(width: Self.copyButtonSize, height: Self.copyButtonSize)
                }
            }
        // Measured only under the pointer, so no other row pays for a geometry read.
        .background {
            if hovered {
                Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
            }
        }
        .overlay(alignment: .topTrailing) {
            if hovered, let sentAt {
                MessageTimeLabel(date: sentAt)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { timeWidth = $0 }
                    .opacity(timeFits ? 1 : 0)
                    .padding(.trailing, Self.copySlot)
            }
        }
        .padding(.horizontal, TranscriptLayout.inset)
        // Equal air above and below keeps an activity disclosure centred between paragraphs.
        .padding(.top, part?.isFirst == false ? 0 : TranscriptLayout.block)
        .padding(.bottom, part?.isLast == false ? MarkdownMetrics.blockGap : TranscriptLayout.block)
        .onHover { isHovered = $0 }
    }

    /// Keep the live answer in one text view. The full block tree changes shape on every delta,
    /// which previously crashed SwiftUI's stack layout during long streamed answers. Once saved,
    /// retain that drawing until the complete Markdown view has laid out, then fade between them.
    @ViewBuilder
    private var prose: some View {
        if isStreaming {
            StreamingMarkdownView(text)
        } else if smoothMarkdownHandoff {
            MarkdownView(text, continuesAnswer: part?.isFirst == false)
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.size.width > 0 && proxy.size.height > 0
                } action: { markdownReady = $0 }
                .opacity(markdownSettled ? 1 : 0)
                .allowsHitTesting(markdownSettled)
                .accessibilityHidden(!markdownSettled)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Over the saved answer and cut to it, never beside it in a stack, which is as tall as
                // the taller of the two. The live drawing wraps a fence's long lines and sets a blank
                // line between quoted paragraphs: that height stayed, empty, long after the fade.
                .overlay {
                    Color.clear
                        .overlay(alignment: .topLeading) { StreamingMarkdownView(text) }
                        .clipped()
                        .opacity(markdownSettled ? 0 : 1)
                        .allowsHitTesting(!markdownSettled)
                        .accessibilityHidden(markdownSettled)
                }
                .task(id: markdownReady) {
                    guard markdownReady, !markdownSettled else { return }
                    // Draw the same text as the live tail for the first frames of the saved row.
                    // The complete block layout is already under the live drawing when it fades in.
                    try? await Task.sleep(for: .milliseconds(35))
                    guard !Task.isCancelled else { return }
                    if reduceMotion {
                        markdownSettled = true
                    } else {
                        withAnimation(.easeOut(duration: 0.18)) { markdownSettled = true }
                    }
                }
        } else {
            MarkdownView(text, continuesAnswer: part?.isFirst == false)
        }
    }
}
