import SwiftUI
import AppKit
import BloomCore

/// A parsed answer, and everything derived from the parse that a caller would otherwise derive
/// again on every pass.
private final class MarkdownBlockBox: NSObject {
    let blocks: [MarkdownBlock]

    /// Every address the answer holds, in order and without repeats.
    ///
    /// Found once, here, because `LinkPolicy.addresses(in:)` walks the whole block tree and every
    /// inline run inside it, and `MarkdownView.body` asked for it in front of blocks that were
    /// already cached: the parse was kept and the walk over its result was not, so a settled row
    /// paid for it on every pass of the transcript's list. It depends on the blocks and the scheme
    /// allowlist, both included in the parse cache key.
    let addresses: [String]

    init(_ blocks: [MarkdownBlock], addresses: [String]) {
        self.blocks = blocks
        self.addresses = addresses
    }

    convenience init(_ blocks: [MarkdownBlock], allowedSchemes: Set<String>) {
        self.init(blocks, addresses: LinkPolicy.addresses(in: blocks, allowedSchemes: allowedSchemes))
    }
}

private enum MarkdownParseCache {
    /// **Bounded by bytes, not by rows**, which is the conclusion `TranscriptEventCache` reached
    /// and this never revisited. It was 160, and the workspace those measurements were taken
    /// against holds 1,306 messages, so one scroll from the bottom to the top evicted every
    /// answer in it and re-parsed all of them on the way back. The eight megabytes below is what
    /// was already doing the bounding.
    ///
    /// `nonisolated(unsafe)` for `SyntaxCache`'s reason and on the same two legs: `NSCache` does
    /// its own locking, and every value in it is a `final class` holding two `let`s of `Sendable`
    /// value types, so nothing a reader gets out of it can be written by anybody. The keys are
    /// bridged `NSString`s, which are immutable too.
    nonisolated(unsafe) static let values: NSCache<NSString, MarkdownBlockBox> = {
        let cache = NSCache<NSString, MarkdownBlockBox>()
        cache.countLimit = 0
        cache.totalCostLimit = 8 * 1_024 * 1_024
        return cache
    }()

    /// A settled answer, parsed once. Nonisolated so a preparation pass can fill this before the
    /// table asks: see `MarkdownPrime`, and `TranscriptPrime` for why the values are safe to share.
    static func parsed(for text: String) -> MarkdownBlockBox {
        let allowedSchemes = TranscriptLink.allowedSchemes
        let key = (allowedSchemes.sorted().joined(separator: ",") + "\0" + text) as NSString
        if let cached = values.object(forKey: key) { return cached }
        let box = MarkdownBlockBox(MarkdownParser.parse(text, allowedSchemes: allowedSchemes), allowedSchemes: allowedSchemes)
        values.setObject(box, forKey: key, cost: text.utf8.count)
        return box
    }

    /// The live tail gets a cache of exactly one entry rather than a share of the one above.
    ///
    /// Streaming an answer produces one prefix per token, every one of them seen for a few
    /// milliseconds and never again. Put through `values` they would be eight megabytes of
    /// prefixes nobody will ask for again, evicting every finished row and leaving the visible
    /// transcript re-parsing settled prose on its next redraw. One entry is still worth keeping,
    /// because SwiftUI is free to evaluate a body more than once for the same value.
    ///
    /// **The main actor's, and it stays there.** `values` is an `NSCache` and does its own
    /// locking; this is a plain `var`, so it is the one thing here a preparation pass may not
    /// touch. Nothing off the main actor has a live tail to draw anyway.
    ///
    /// The addresses in this one are always empty, and that is not an omission: a run that is
    /// still arriving offers none, so there is nothing for the walk to find and nothing yet worth
    /// finding. See `MarkdownView.body`.
    @MainActor private static var streamed: (text: String, allowedSchemes: Set<String>, box: MarkdownBlockBox)?

    @MainActor static func streamingParsed(for text: String) -> MarkdownBlockBox {
        let allowedSchemes = TranscriptLink.allowedSchemes
        if let streamed, streamed.text == text, streamed.allowedSchemes == allowedSchemes { return streamed.box }
        let box = MarkdownBlockBox(MarkdownParser.parse(text, allowedSchemes: allowedSchemes), addresses: [])
        streamed = (text, allowedSchemes, box)
        return box
    }
}

/// Parsing a settled answer before anything asks for it. See `TranscriptPrime`.
///
/// A function rather than the cache widened, because `MarkdownBlockBox` is this file's and the
/// blocks inside it are the core's. The blocks come back so the caller can prime the fences in
/// them.
enum MarkdownPrime {
    static func blocks(of text: String) -> [MarkdownBlock] {
        MarkdownParseCache.parsed(for: text).blocks
    }
}

/// Agent prose needs structural rendering and a parse cache because transcript rows update while streaming.
public struct MarkdownView: View {
    private let text: String
    private let isStreaming: Bool
    /// A later part of a long answer cut into rows: its first block is not the answer's first.
    private let continuesAnswer: Bool
    @State private var selection = TranscriptTextSelection()
    @AppStorage(TranscriptLinkPreferences.key) private var allowedLinkSchemes = ""

    /// - Parameter isStreaming: whether this text is still being written. It changes nothing about
    ///   what is drawn, only which cache the parse goes through. See
    ///   `MarkdownParseCache.streamingParsed(for:)`.
    public init(_ text: String, isStreaming: Bool = false, continuesAnswer: Bool = false) {
        self.text = text
        self.isStreaming = isStreaming
        self.continuesAnswer = continuesAnswer
    }

    public var body: some View {
        // Which addresses may be opened, and which may not, is `LinkPolicy.opens`. It is not
        // a rule about this view: the user's own bubble is drawn by a different one and goes
        // through the same door. The walk that finds them happens where the parse does, so a
        // settled answer pays for neither twice. See `MarkdownBlockBox.addresses`.
        //
        // Not while it is still being written. A menu rebuilt on every token would be work done
        // for a reader who is not there yet, and there is nothing to copy until the sentence
        // carrying the address has finished arriving, so the streaming slot holds none.
        let parsed = isStreaming
            ? MarkdownParseCache.streamingParsed(for: text)
            : MarkdownParseCache.parsed(for: text)
        MarkdownBlocksView(blocks: parsed.blocks, continuesAnswer: continuesAnswer)
            .id(allowedLinkSchemes)
            .environment(\.transcriptTextSelection, selection)
            .onAppear { selection.source = text }
            .onChange(of: text) { _, value in selection.source = value }
            .environment(\.markdownIsStreaming, isStreaming)
            .opensTranscriptLinks()
            .transcriptLinkMenu(parsed.addresses)
            .transcriptLinkActions(parsed.addresses)
    }
}

/// Whether the answer these blocks belong to is still arriving, and what to do with a link in
/// them. Both are the enclosing `MarkdownView`'s to know, and both are needed several levels down
/// inside a quote, a list or a table cell, so they travel as environment rather than as arguments
/// threaded through every recursion.
extension View {
    /// What every markdown row below this point does with a link.
    ///
    /// Set once, by the view that knows which workspace the transcript belongs to, rather than
    /// per row. That alone was not enough: the value is built in a computed property, so it is a
    /// fresh struct every pass, and a struct of closures cannot be compared. See
    /// `TranscriptLinkActions`, which is `Equatable` on its identity for this reason.
    func markdownLinkActions(_ actions: TranscriptLinkActions) -> some View {
        environment(\.markdownLinkActions, actions)
    }
}

extension EnvironmentValues {
    @Entry var markdownProseMeasure: CGFloat = .infinity
    @Entry var markdownIsStreaming: Bool = false
    @Entry var markdownLinkActions = TranscriptLinkActions()
    @Entry var markdownLineSpacingOverride: CGFloat?
}

private extension View {
    /// Draws `side` in a column of a known width before this view.
    ///
    /// Not an `HStack`, which ranks its children by asking each its size at no width and at any
    /// width before the real one. Every list level asked its whole content three times over, and an
    /// answer of nested lists held the main thread 0.6 to 1.3 seconds as it landed.
    func hanging(
        width: CGFloat, gap: CGFloat, alignment: Alignment, @ViewBuilder side: () -> some View
    ) -> some View {
        padding(.leading, width + gap)
            .background(alignment: alignment) { side().frame(width: width) }
    }

    /// Baseline, not top, which sat the marker a fraction above the line it marks.
    func hangingMarker(width: CGFloat, @ViewBuilder marker: () -> some View) -> some View {
        hanging(
            width: width, gap: Metrics.spacingSmall,
            alignment: Alignment(horizontal: .leading, vertical: .firstTextBaseline), side: marker
        )
    }
}

private struct MarkdownBlocksView: View {
    let blocks: [MarkdownBlock]
    var continuesAnswer = false
    var foreground = Palette.textPrimary
    var copyPrefix = ""

    var body: some View {
        VStack(alignment: .leading, spacing: MarkdownMetrics.blockGap) {
            // Over the indices rather than over `Array(blocks.enumerated())`, which allocates a
            // second array of pairs every pass to draw the same blocks. The same change is made
            // everywhere below it, and the identity is what it always was: a block's position.
            ForEach(blocks.indices, id: \.self) { offset in
                MarkdownBlockView(
                    block: blocks[offset], foreground: foreground, isFirst: offset == 0 && !continuesAnswer,
                    copyPrefix: offset == 0 ? copyPrefix : ""
                )
            }
        }
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let foreground: Color
    /// A heading only claims space above it when there is something above it to be separated from.
    var isFirst = false
    var copyPrefix = ""

    /// The marker column follows the conversation's text size, otherwise a raised body size pushes
    /// "10." straight out of a column sized for the default one. This was a `@ScaledMetric`, which
    /// on macOS never moves: there is no Dynamic Type for it to track.
    @Environment(\.fontScale) private var fontScale
    /// The conversation's face, for the same reason: prose set in it, inline code paired to it.
    @Environment(\.chatFont) private var chatFont
    /// And its line height, which the `Text` branch below inherits through the environment but
    /// the `NSTextView` one has to be handed as a number.
    @Environment(\.chatLineHeight) private var chatLineHeight
    @Environment(\.markdownProseMeasure) private var proseMeasure
    @Environment(\.markdownIsStreaming) private var isStreaming
    @Environment(\.markdownLinkActions) private var linkActions
    @Environment(\.markdownLineSpacingOverride) private var lineSpacingOverride

    private var markerWidth: CGFloat { MarkdownMetrics.markerWidth * fontScale }
    private var markerLineHeight: CGFloat {
        let font = Typo.body.resolvedNSFont(scale: fontScale, face: chatFont)
        return font.ascender - font.descender + font.leading
    }
    private var proseListLineSpacing: CGFloat {
        TranscriptLayout.proseLeading(
            Typo.body, scale: fontScale, face: chatFont, lineHeight: chatLineHeight
        )
    }
    private var listLineSpacing: CGFloat {
        TranscriptLayout.proseLeading(
            Typo.body,
            scale: fontScale,
            face: chatFont,
            ratio: chatLineHeight.listRatio
        )
    }

    /// Prose lists separate ideas; checklists keep their tighter scanning rhythm.
    private func listItemGap(tight: Bool, prose: Bool = false) -> CGFloat {
        TranscriptLayout.listItemGap(
            Typo.body, scale: fontScale, face: chatFont, lineHeight: chatLineHeight,
            tight: tight, prose: prose
        )
    }

    @ViewBuilder
    var body: some View {
        switch block {
        case let .paragraph(inline):
            inlineText(inline, rung: Typo.body, color: foreground)
                .frame(maxWidth: proseMeasure, alignment: .leading)
        case let .heading(level, inline):
            // Three real steps rather than one. Every level used to land on reading size and
            // differ only in weight, so an agent that structured its answer with headings got a
            // wall of bold sentences and no structure at all.
            inlineText(inline, rung: Self.headingFont(level), color: foreground)
                .frame(maxWidth: proseMeasure, alignment: .leading)
                .padding(.top, isFirst ? 0 : MarkdownMetrics.headingLead)
        case let .codeBlock(code, language, info):
            CodeBlockView(code: code, language: language, info: info)
        case let .bulletList(items, tight):
            list(items: items, start: nil, tight: tight)
        case let .numberedList(start, items, tight):
            list(items: items, start: start, tight: tight)
        case let .taskList(items):
            taskList(items)
                .frame(maxWidth: proseMeasure, alignment: .leading)
        case let .blockQuote(blocks):
            MarkdownBlocksView(blocks: blocks, foreground: Palette.textSecondary)
                .hanging(width: TranscriptLayout.rule, gap: TranscriptLayout.block, alignment: .topLeading) {
                    Rectangle().fill(Palette.border)
                }
        case let .table(headers, rows, alignments):
            table(headers: headers, rows: rows, alignments: alignments)
        case .thematicBreak:
            Hairline()
        }
    }

    private static func headingFont(_ level: Int) -> ScaledFont {
        switch level {
        case 1: Typo.heading
        case 2: Typo.title
        default: Typo.bodyEmphasis
        }
    }

    /// Every run joins the answer's native selection scope, including prose without links.
    private func inlineText(
        _ inline: [MarkdownInline], rung: ScaledFont, color: Color, spacing: CGFloat? = nil,
        prefix: String? = nil, separatorBefore: String = "\n\n"
    ) -> some View {
        let text = InlineNSTextCache.make(
            inline,
            font: rung.resolvedNSFont(scale: fontScale, face: chatFont),
            code: rung.monospacedCompanionNSFont(scale: fontScale, face: chatFont),
            color: NSColor(color),
            lineSpacing: spacing ?? lineSpacingOverride ?? TranscriptLayout.proseLeading(
                Typo.body, scale: fontScale, face: chatFont, lineHeight: chatLineHeight
            ),
            isStreaming: isStreaming
        )
        let baseline = TranscriptTextView.firstBaseline(of: text)
        return TranscriptTextView(
            text: text,
            linkColor: Palette.linkNSColor,
            copyPrefix: prefix ?? copyPrefix,
            copySeparatorBefore: separatorBefore,
            actions: linkActions
        )
        // Native text views do not supply a SwiftUI baseline for the list marker beside them.
        .alignmentGuide(.firstTextBaseline) { _ in baseline }
    }

    private func marker(_ text: String) -> some View {
        Text(text)
            .font(Typo.body)
            // Tertiary is the shade a disabled control gets. A bullet is quiet, not switched off,
            // and at a quarter ink it all but vanished against the line it belongs to.
            .foregroundStyle(Palette.textSecondary)
            .monospacedDigit()
            .frame(width: markerWidth, alignment: .trailing)
    }

    private func list(items: [[MarkdownBlock]], start: Int?, tight: Bool) -> some View {
        VStack(alignment: .leading, spacing: listItemGap(tight: tight, prose: true)) {
            ForEach(items.indices, id: \.self) { offset in
                MarkdownBlocksView(
                    blocks: items[offset], foreground: foreground,
                    copyPrefix: start.map { "\($0 + offset). " } ?? "• "
                )
                    .lineSpacing(proseListLineSpacing)
                    .environment(\.markdownLineSpacingOverride, proseListLineSpacing)
                    // An item with nothing in it is still the line its marker takes.
                    .frame(maxWidth: .infinity, minHeight: markerLineHeight, alignment: .topLeading)
                    .hangingMarker(width: markerWidth) {
                        marker(start.map { "\($0 + offset)." } ?? "\u{2022}")
                    }
            }
        }
    }

    private func taskList(_ items: [(checked: Bool, inline: [MarkdownInline])]) -> some View {
        // Tight, always: a task list carries no blank-line flag out of the parser, and it is
        // written as a checklist rather than as a run of paragraphs.
        VStack(alignment: .leading, spacing: listItemGap(tight: true)) {
            ForEach(items.indices, id: \.self) { index in
                let item = items[index]
                // The AppKit link renderer reads spacing here, before a modifier below can
                // override the environment. Nested checklists must not inherit prose leading.
                inlineText(
                    item.inline, rung: Typo.body, color: foreground, spacing: listLineSpacing,
                    prefix: item.checked ? "[x] " : "[ ] "
                )
                    .lineSpacing(listLineSpacing)
                    .environment(\.markdownLineSpacingOverride, listLineSpacing)
                    .hangingMarker(width: markerWidth) {
                        Image(systemName: item.checked ? "checkmark.square.fill" : "square")
                            .font(Typo.body)
                            .foregroundStyle(item.checked ? Palette.positive : Palette.textTertiary)
                            .frame(width: markerWidth, alignment: .trailing)
                            .accessibilityLabel(item.checked ? "Done" : "Not done")
                    }
            }
        }
    }

    private func table(headers: [[MarkdownInline]], rows: [[[MarkdownInline]]], alignments: [TableAlignment]) -> some View {
        MarkdownTableLayout(columns: headers.count) {
            ForEach(headers.indices, id: \.self) { column in
                tableCell(
                    headers[column],
                    rung: Typo.labelEmphasis,
                    alignment: alignment(at: column, in: alignments),
                    isLastColumn: column == headers.count - 1,
                    isLastRow: rows.isEmpty,
                    separatorBefore: column == 0 ? "\n\n" : "\t"
                )
                .background(Palette.surfaceSunken)
            }
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                ForEach(row.indices, id: \.self) { column in
                    tableCell(
                        row[column],
                        rung: Typo.label,
                        alignment: alignment(at: column, in: alignments),
                        isLastColumn: column == row.count - 1,
                        isLastRow: index == rows.count - 1,
                        separatorBefore: column == 0 ? "\n" : "\t"
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerSmall))
        .overlay {
            RoundedRectangle(cornerRadius: Metrics.cornerSmall)
                .strokeBorder(Palette.border, lineWidth: Metrics.outline)
        }
    }

    private func tableCell(
        _ inline: [MarkdownInline],
        rung: ScaledFont,
        alignment: Alignment,
        isLastColumn: Bool,
        isLastRow: Bool,
        separatorBefore: String
    ) -> some View {
        inlineText(inline, rung: rung, color: foreground, separatorBefore: separatorBefore)
            .padding(.horizontal, Metrics.spacingWide)
            .padding(.vertical, Metrics.spacing)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .overlay(alignment: .trailing) {
                if !isLastColumn { Hairline(axis: .vertical) }
            }
            .overlay(alignment: .bottom) {
                if !isLastRow { Hairline() }
            }
    }

    private func alignment(at index: Int, in alignments: [TableAlignment]) -> Alignment {
        guard alignments.indices.contains(index) else { return .leading }
        return switch alignments[index] {
        case .leading: .topLeading
        case .center: .top
        case .trailing: .topTrailing
        }
    }
}

/// The same inline tree as an `NSAttributedString`, for the rows that hold a link.
///
/// A twin of `InlineAttributes` rather than a conversion of it. A SwiftUI `AttributedString`
/// carries `Font` and `Color`, which are descriptions the renderer resolves and cannot be read
/// back out, so the AppKit side has to be built from the tree with real faces and real colours.
/// The two walk the same cases in the same order for that reason.
///
/// Links get the `.link` attribute and nothing else: their colour comes from the text view's
/// `linkTextAttributes` and their underline appears only under the pointer. See
/// `TranscriptTextView`.
@MainActor
enum InlineNSAttributes {
    static func make(
        _ inline: [MarkdownInline],
        font: NSFont,
        code: NSFont,
        color: NSColor,
        lineSpacing: CGFloat
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping

        let output = NSMutableAttributedString()
        render(inline, font: font, code: code, color: color, traits: [], into: output)
        TranscriptLink.addSourceIcons(to: output)
        output.addAttribute(
            .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: output.length)
        )
        return output
    }

    private static func render(
        _ values: [MarkdownInline],
        font: NSFont,
        code: NSFont,
        color: NSColor,
        traits: NSFontTraitMask,
        into output: NSMutableAttributedString
    ) {
        for value in values {
            switch value {
            case let .text(text):
                let child = run(text, font: faced(font, traits), color: color)
                for (range, url) in SourceReference.links(in: text) { child.addAttribute(.link, value: url, range: range) }
                output.append(child)
            case let .emphasis(children):
                render(children, font: font, code: code, color: color, traits: traits.union(.italicFontMask), into: output)
            case let .strong(children):
                render(children, font: font, code: code, color: color, traits: traits.union(.boldFontMask), into: output)
            case let .strikethrough(children):
                let start = output.length
                render(children, font: font, code: code, color: color, traits: traits, into: output)
                output.addAttribute(
                    .strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                    range: NSRange(location: start, length: output.length - start)
                )
            case let .code(text):
                let child = run(text, font: faced(code, traits), color: color)
                let target = SourceReference.url(text)
                child.addAttribute(
                    target == nil ? .backgroundColor : .bloomInlineCodeBackground,
                    value: Palette.hoverNSColor,
                    range: NSRange(location: 0, length: child.length)
                )
                if let target {
                    child.addAttribute(.link, value: target, range: NSRange(location: 0, length: child.length))
                }
                output.append(child)
            case let .link(text, url):
                let start = output.length
                render(text, font: font, code: code, color: color, traits: traits, into: output)
                if let target = SourceReference.url(url) ?? URL(string: url),
                   TranscriptLink.opens(target) || SourceReference.url(url) != nil {
                    output.addAttribute(
                        .link, value: target,
                        range: NSRange(location: start, length: output.length - start)
                    )
                }
            case let .image(alt, url):
                // A transcript row has no room for the picture, so it is the alternative text,
                // linked to the image where the address is one Bloom opens.
                render([.link(text: [.text(alt)], url: url)], font: font, code: code, color: color, traits: traits, into: output)
            case .lineBreak:
                output.append(run("\n", font: faced(font, traits), color: color))
            }
        }
    }

    private static func run(_ text: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }

    /// Bold and italic asked of the font manager rather than of a descriptor, because a face that
    /// has no italic gets an oblique this way instead of silently staying upright.
    private static func faced(_ font: NSFont, _ traits: NSFontTraitMask) -> NSFont {
        guard !traits.isEmpty else { return font }
        return NSFontManager.shared.convert(font, toHaveTrait: traits)
    }

    /// Whether this run holds anything worth an `NSTextView`.
    static func hasLink(_ values: [MarkdownInline]) -> Bool {
        values.contains { value in
            switch value {
            case .link, .image: true
            case let .emphasis(children), let .strong(children), let .strikethrough(children):
                hasLink(children)
            case let .code(text): SourceReference.url(text) != nil
            case let .text(text): !SourceReference.links(in: text).isEmpty
            case .lineBreak: false
            }
        }
    }
}

private final class InlineAttributesKey: NSObject {
    let inline: [MarkdownInline]
    let allowedSchemes = TranscriptLink.allowedSchemes
    let font: Font
    let code: Font
    let color: Color
    private let cachedHash: Int

    init(inline: [MarkdownInline], font: Font, code: Font, color: Color) {
        self.inline = inline
        self.font = font
        self.code = code
        self.color = color
        cachedHash = Self.hash(of: inline, font: font, code: code, color: color)
    }

    /// **A weak hash, on purpose, and the equality below is unchanged.**
    ///
    /// This was `hasher.combine(inline)`, which walks the recursive tree and SipHashes every string
    /// in it, so looking a cached paragraph up cost a pass over the whole paragraph. What it was
    /// guarding is `isEqual`'s `inline == other.inline`, and that comparison almost never walks
    /// anything: the blocks come out of `MarkdownParseCache`, so both sides are the same array
    /// buffer and `Array.==` answers on identity alone. The lookup was paying the full price of the
    /// comparison it exists to avoid.
    ///
    /// So the hash is the paragraph's shape rather than its contents: how many runs it has, what
    /// the first and last of them are, and the presentation. Two paragraphs that agree on all of
    /// that land in one bucket and are told apart by `isEqual`, which is exact. A weaker hash can
    /// only cost bucket collisions; it cannot return the wrong string.
    private static func hash(of inline: [MarkdownInline], font: Font, code: Font, color: Color) -> Int {
        var hasher = Hasher()
        hasher.combine(inline.count)
        if let first = inline.first { combine(first, into: &hasher) }
        if let last = inline.last, inline.count > 1 { combine(last, into: &hasher) }
        hasher.combine(font)
        hasher.combine(code)
        hasher.combine(color)
        return hasher.finalize()
    }

    /// How much of a run's text is looked at. Long enough that two paragraphs opening on the same
    /// few words are still told apart, short enough that the walk is bounded.
    private static let sample = 24

    /// One run, as a case tag and a bounded amount of what is in it.
    private static func combine(_ value: MarkdownInline, into hasher: inout Hasher) {
        switch value {
        case let .text(text):
            hasher.combine(0)
            hasher.combine(text.utf8.count)
            hasher.combine(text.prefix(sample))
        case let .code(text):
            hasher.combine(1)
            hasher.combine(text.utf8.count)
            hasher.combine(text.prefix(sample))
        case let .emphasis(children):
            hasher.combine(2)
            hasher.combine(children.count)
        case let .strong(children):
            hasher.combine(3)
            hasher.combine(children.count)
        case let .strikethrough(children):
            hasher.combine(4)
            hasher.combine(children.count)
        case let .link(text, url):
            hasher.combine(5)
            hasher.combine(text.count)
            hasher.combine(url.utf8.count)
            hasher.combine(url.prefix(sample))
        case .lineBreak:
            hasher.combine(6)
        case let .image(alt, url):
            hasher.combine(7)
            hasher.combine(alt.prefix(sample))
            hasher.combine(url.prefix(sample))
        }
    }

    override var hash: Int { cachedHash }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? InlineAttributesKey else { return false }
        return cachedHash == other.cachedHash
            && inline == other.inline
            && allowedSchemes == other.allowedSchemes
            && font == other.font
            && code == other.code
            && color == other.color
    }
}

private final class InlineAttributesBox {
    let value: AttributedString

    init(_ value: AttributedString) { self.value = value }
}

/// Keeps parsed paragraphs from rebuilding the same styled string on unrelated view updates.
///
/// Inline runs, both fonts and the foreground colour all participate in exact equality so a
/// cached value cannot cross between structurally equal text rendered with different presentation,
/// which now includes the same paragraph seen in two different conversation faces.
@MainActor
enum InlineAttributes {
    private static let values: NSCache<InlineAttributesKey, InlineAttributesBox> = {
        let cache = NSCache<InlineAttributesKey, InlineAttributesBox>()
        cache.countLimit = 1_000
        return cache
    }()

    static func make(
        _ inline: [MarkdownInline],
        font: Font,
        code: Font,
        color: Color
    ) -> AttributedString {
        let key = InlineAttributesKey(inline: inline, font: font, code: code, color: color)
        if let cached = values.object(forKey: key) { return cached.value }

        let value = render(inline, font: font, code: code, color: color, intents: [])
        values.setObject(InlineAttributesBox(value), forKey: key)
        return value
    }

    static func render(
        _ values: [MarkdownInline],
        font: Font,
        code: Font,
        color: Color,
        intents: InlinePresentationIntent
    ) -> AttributedString {
        var output = AttributedString()
        for value in values {
            switch value {
            case let .text(text):
                output += run(text, font: font, color: color, intents: intents)
            case let .emphasis(children):
                output += render(children, font: font, code: code, color: color, intents: intents.union(.emphasized))
            case let .strong(children):
                output += render(children, font: font, code: code, color: color, intents: intents.union(.stronglyEmphasized))
            case let .strikethrough(children):
                var child = render(children, font: font, code: code, color: color, intents: intents)
                child.strikethroughStyle = .single
                output += child
            case let .code(text):
                var child = AttributedString(text)
                // Derived from the run it sits in rather than pinned to `Typo.code`, and carrying
                // whatever emphasis is around it. Pinned, a span of code dropped a rung inside a
                // paragraph and two inside a heading, took the primary colour inside a quote that
                // was set secondary, and stayed upright inside bold and italic.
                child.font = code
                child.foregroundColor = color
                child.backgroundColor = Palette.hover
                if !intents.isEmpty { child.inlinePresentationIntent = intents }
                output += child
            case let .link(text, url):
                // The same `opens` gate as the AppKit twin above, styling included: without it a
                // streaming row drew a scheme the app refuses as a live blue link that did
                // nothing when clicked, then flipped to plain text as the row settled, which is
                // the settle-jump this renderer pair exists to prevent.
                if let target = SourceReference.url(url) ?? URL(string: url),
                   TranscriptLink.opens(target) || SourceReference.url(url) != nil {
                    var child = render(text, font: font, code: code, color: Palette.link, intents: intents)
                    child.foregroundColor = Palette.link
                    child.underlineStyle = .single
                    child.link = target
                    output += child
                } else {
                    output += render(text, font: font, code: code, color: color, intents: intents)
                }
            case let .image(alt, url):
                output += render([.link(text: [.text(alt)], url: url)], font: font, code: code, color: color, intents: intents)
            case .lineBreak:
                output += run("\n", font: font, color: color, intents: intents)
            }
        }
        return output
    }

    private static func run(_ text: String, font: Font, color: Color, intents: InlinePresentationIntent) -> AttributedString {
        var value = AttributedString(text)
        value.font = font
        value.foregroundColor = color
        if !intents.isEmpty { value.inlinePresentationIntent = intents }
        return value
    }
}
