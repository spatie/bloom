import Foundation

/// The alignment declared by a table separator row is retained so presentation stays outside parsing.
public enum TableAlignment: Sendable, Hashable {
    case leading
    case center
    case trailing
}

/// A small semantic inline tree preserves agent output that AttributedString alone cannot safely parse.
public indirect enum MarkdownInline: Sendable, Hashable {
    case text(String)
    case emphasis([MarkdownInline])
    case strong([MarkdownInline])
    case strikethrough([MarkdownInline])
    case code(String)
    case link(text: [MarkdownInline], url: String)
    /// `![alt](url)`. The transcript draws the alternative text; a document preview draws the picture.
    case image(alt: String, url: String)
    case lineBreak
}

/// Transcript markdown is represented as blocks so streaming code and structural prose are never dropped.
public indirect enum MarkdownBlock: Identifiable, Sendable, Hashable {
    case paragraph(inline: [MarkdownInline])
    case heading(level: Int, inline: [MarkdownInline])
    case codeBlock(code: String, language: Language, info: String)
    case bulletList(items: [[MarkdownBlock]], tight: Bool)
    case numberedList(start: Int, items: [[MarkdownBlock]], tight: Bool)
    case taskList(items: [(checked: Bool, inline: [MarkdownInline])])
    case blockQuote(blocks: [MarkdownBlock])
    case table(headers: [[MarkdownInline]], rows: [[[MarkdownInline]]], alignments: [TableAlignment])
    case thematicBreak

    public var id: Int {
        var hasher = Hasher()
        hash(into: &hasher)
        return hasher.finalize()
    }

    public static func == (lhs: MarkdownBlock, rhs: MarkdownBlock) -> Bool {
        switch (lhs, rhs) {
        case let (.paragraph(a), .paragraph(b)):
            a == b
        case let (.heading(al, ai), .heading(bl, bi)):
            al == bl && ai == bi
        case let (.codeBlock(ac, al, ai), .codeBlock(bc, bl, bi)):
            ac == bc && al == bl && ai == bi
        case let (.bulletList(ai, at), .bulletList(bi, bt)):
            ai == bi && at == bt
        case let (.numberedList(as_, ai, at), .numberedList(bs, bi, bt)):
            as_ == bs && ai == bi && at == bt
        case let (.taskList(a), .taskList(b)):
            a.count == b.count && zip(a, b).allSatisfy { $0.checked == $1.checked && $0.inline == $1.inline }
        case let (.blockQuote(a), .blockQuote(b)):
            a == b
        case let (.table(ah, ar, aa), .table(bh, br, ba)):
            ah == bh && ar == br && aa == ba
        case (.thematicBreak, .thematicBreak):
            true
        default:
            false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case let .paragraph(inline):
            hasher.combine(0); hasher.combine(inline)
        case let .heading(level, inline):
            hasher.combine(1); hasher.combine(level); hasher.combine(inline)
        case let .codeBlock(code, language, info):
            hasher.combine(2); hasher.combine(code); hasher.combine(language); hasher.combine(info)
        case let .bulletList(items, tight):
            hasher.combine(3); hasher.combine(items); hasher.combine(tight)
        case let .numberedList(start, items, tight):
            hasher.combine(4); hasher.combine(start); hasher.combine(items); hasher.combine(tight)
        case let .taskList(items):
            hasher.combine(5)
            for item in items { hasher.combine(item.checked); hasher.combine(item.inline) }
        case let .blockQuote(blocks):
            hasher.combine(6); hasher.combine(blocks)
        case let .table(headers, rows, alignments):
            hasher.combine(7); hasher.combine(headers); hasher.combine(rows); hasher.combine(alignments)
        case .thematicBreak:
            hasher.combine(8)
        }
    }
}

/// A bounded hand-written parser keeps partial, rapidly changing transcript text cheap and deterministic.
public enum MarkdownParser: Sendable {
    public static func parse(_ text: String, allowedSchemes: Set<String> = []) -> [MarkdownBlock] {
        var parser = BlockParser(lines: lines(of: text), allowIndentedCode: true, allowedSchemes: allowedSchemes)
        return parser.parse()
    }

    /// The text's lines, and the lines each top-level block was read from. A block is read from
    /// its own first line onwards with nothing carried over, so text cut where one starts parses
    /// to the same blocks. See `TranscriptAnswerParts`.
    public static func topLevelBlocks(of text: String) -> (lines: [String], blocks: [Range<Int>]) {
        let lines = lines(of: text)
        var parser = BlockParser(lines: lines, allowIndentedCode: true)
        return (lines, parser.parseTracked().map(\.lines))
    }

    private static func lines(of text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }
}

private struct ListMarker {
    var ordered: Bool
    var number: Int
    var indent: Int
    var contentOffset: Int
    var content: String
}

private struct BlockParser {
    let lines: [String]
    let allowIndentedCode: Bool
    var allowedSchemes: Set<String> = []
    var index = 0

    mutating func parse() -> [MarkdownBlock] {
        parseTracked().map(\.block)
    }

    mutating func parseTracked() -> [(block: MarkdownBlock, lines: Range<Int>)] {
        var blocks: [(block: MarkdownBlock, lines: Range<Int>)] = []
        while index < lines.count {
            let previous = index
            if isBlank(lines[index]) {
                index += 1
                continue
            }
            let block = parseBlock()
            if index <= previous { index = previous + 1 }
            blocks.append((block, previous..<index))
        }
        return blocks
    }

    private mutating func parseBlock() -> MarkdownBlock {
        if let block = parseFence() { return block }
        if let block = parseATXHeading() { return block }
        if let block = parseQuote() { return block }
        if let block = parseList() { return block }
        if let block = parseIndentedCode() { return block }
        if isThematicBreak(lines[index]) {
            index += 1
            return .thematicBreak
        }
        if let block = parseTable() { return block }
        return parseParagraphOrSetext()
    }

    private mutating func parseFence() -> MarkdownBlock? {
        guard let opening = fence(in: lines[index], closing: false) else { return nil }
        index += 1
        var codeLines: [String] = []
        while index < lines.count {
            if let candidate = fence(in: lines[index], closing: true),
               candidate.character == opening.character,
               candidate.count >= opening.count {
                index += 1
                break
            }
            codeLines.append(lines[index])
            index += 1
        }
        let info = opening.info.trimmingCharacters(in: .whitespaces)
        let tag = info.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
        return .codeBlock(code: codeLines.joined(separator: "\n"), language: Language.detect(fenceInfo: tag), info: info)
    }

    private mutating func parseATXHeading() -> MarkdownBlock? {
        let line = trimUpToThreeSpaces(lines[index])
        let count = line.prefix(while: { $0 == "#" }).count
        guard count > 0, count <= 6 else { return nil }
        let markerEnd = line.index(line.startIndex, offsetBy: count)
        guard markerEnd == line.endIndex || line[markerEnd].isWhitespace else { return nil }
        var content = String(line[markerEnd...]).trimmingCharacters(in: .whitespaces)
        while content.last == "#" { content.removeLast() }
        content = content.trimmingCharacters(in: .whitespaces)
        index += 1
        return .heading(level: count, inline: InlineParser.parse(content, allowedSchemes: allowedSchemes))
    }

    private mutating func parseQuote() -> MarkdownBlock? {
        guard quoteContent(lines[index]) != nil else { return nil }
        var quoted: [String] = []
        while index < lines.count {
            if let content = quoteContent(lines[index]) {
                quoted.append(content)
                index += 1
            } else if !isBlank(lines[index]) && !startsBlock(lines[index], at: index) {
                quoted.append(lines[index])
                index += 1
            } else {
                break
            }
        }
        var nested = BlockParser(lines: quoted, allowIndentedCode: true, allowedSchemes: allowedSchemes)
        return .blockQuote(blocks: nested.parse())
    }

    private mutating func parseList() -> MarkdownBlock? {
        guard let first = listMarker(lines[index]) else { return nil }
        let ordered = first.ordered
        let baseIndent = first.indent
        let start = first.number
        var items: [[MarkdownBlock]] = []
        var tasks: [(checked: Bool, inline: [MarkdownInline])?] = []
        var tight = true

        while index < lines.count {
            guard let marker = listMarker(lines[index]), marker.ordered == ordered, marker.indent == baseIndent else { break }
            index += 1
            var itemLines = [marker.content]
            var separated = false
            // A blank line only spreads a list out when something follows it: more of the same
            // item, or another item. Counting the blank line that simply ends the last item made
            // every list loose, because that is how every list in a document ends, and the tight
            // case the renderer draws was reachable only at the very end of a message.
            var blankPending = false

            while index < lines.count {
                if isBlank(lines[index]) {
                    blankPending = true
                    itemLines.append("")
                    index += 1
                    if index >= lines.count { break }
                    continue
                }
                if let next = listMarker(lines[index]), next.indent == baseIndent {
                    break
                }
                let indentation = leadingSpaces(lines[index])
                guard indentation > baseIndent else { break }
                let remove = min(indentation, marker.contentOffset)
                itemLines.append(dropLeadingColumns(lines[index], remove))
                if blankPending {
                    separated = true
                    blankPending = false
                }
                index += 1
            }

            if blankPending, index < lines.count, let next = listMarker(lines[index]),
               next.ordered == ordered, next.indent == baseIndent {
                separated = true
            }

            while itemLines.last.map(isBlank) == true { itemLines.removeLast() }
            tight = tight && !separated
            let task = taskContent(itemLines, allowedSchemes: allowedSchemes)
            tasks.append(task)
            var nested = BlockParser(lines: itemLines, allowIndentedCode: false, allowedSchemes: allowedSchemes)
            items.append(nested.parse())
        }

        if !ordered, tasks.count == items.count, tasks.allSatisfy({ $0 != nil }) {
            return .taskList(items: tasks.compactMap { $0 })
        }
        return ordered ? .numberedList(start: start, items: items, tight: tight) : .bulletList(items: items, tight: tight)
    }

    private mutating func parseIndentedCode() -> MarkdownBlock? {
        guard allowIndentedCode, leadingSpaces(lines[index]) >= 4 else { return nil }
        var code: [String] = []
        while index < lines.count {
            if isBlank(lines[index]) {
                code.append("")
                index += 1
            } else if leadingSpaces(lines[index]) >= 4 {
                code.append(dropLeadingColumns(lines[index], 4))
                index += 1
            } else {
                break
            }
        }
        while code.last == "" { code.removeLast() }
        return .codeBlock(code: code.joined(separator: "\n"), language: .plainText, info: "")
    }

    private mutating func parseTable() -> MarkdownBlock? {
        guard index + 1 < lines.count,
              lines[index].contains("|"),
              let alignments = tableAlignments(lines[index + 1]) else { return nil }
        let headerCells = tableCells(lines[index])
        guard !headerCells.isEmpty, headerCells.count == alignments.count else { return nil }
        index += 2
        var rows: [[[MarkdownInline]]] = []
        while index < lines.count, lines[index].contains("|"), !isBlank(lines[index]) {
            var cells = tableCells(lines[index])
            if cells.count < alignments.count { cells += Array(repeating: "", count: alignments.count - cells.count) }
            rows.append(cells.prefix(alignments.count).map { InlineParser.parse($0, allowedSchemes: allowedSchemes) })
            index += 1
        }
        return .table(headers: headerCells.map { InlineParser.parse($0, allowedSchemes: allowedSchemes) }, rows: rows, alignments: alignments)
    }

    private mutating func parseParagraphOrSetext() -> MarkdownBlock {
        if index + 1 < lines.count, let level = setextLevel(lines[index + 1]), !isBlank(lines[index]) {
            let content = lines[index].trimmingCharacters(in: .whitespaces)
            index += 2
            return .heading(level: level, inline: InlineParser.parse(content, allowedSchemes: allowedSchemes))
        }

        var paragraph: [String] = []
        while index < lines.count, !isBlank(lines[index]) {
            if !paragraph.isEmpty && startsBlock(lines[index], at: index) { break }
            if !paragraph.isEmpty && index + 1 < lines.count && tableAlignments(lines[index + 1]) != nil { break }
            paragraph.append(lines[index])
            index += 1
        }
        return .paragraph(inline: InlineParser.parseLines(paragraph, allowedSchemes: allowedSchemes))
    }

    private func startsBlock(_ line: String, at position: Int) -> Bool {
        fence(in: line, closing: false) != nil
            || atxLevel(line) != nil
            || quoteContent(line) != nil
            || listMarker(line) != nil
            || isThematicBreak(line)
            || (allowIndentedCode && leadingSpaces(line) >= 4)
            || (position + 1 < lines.count && line.contains("|") && tableAlignments(lines[position + 1]) != nil)
    }
}

private struct Fence {
    var character: Character
    var count: Int
    var info: String
}

private func fence(in source: String, closing: Bool) -> Fence? {
    let line = trimUpToThreeSpaces(source)
    guard let first = line.first, first == "`" || first == "~" else { return nil }
    var count = 0
    var cursor = line.startIndex
    while cursor < line.endIndex, line[cursor] == first {
        count += 1
        cursor = line.index(after: cursor)
    }
    guard count >= 3 else { return nil }
    let remainder = String(line[cursor...])
    if closing && !remainder.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
    if first == "`" && remainder.contains("`") { return nil }
    return Fence(character: first, count: count, info: remainder)
}

private func atxLevel(_ source: String) -> Int? {
    let line = trimUpToThreeSpaces(source)
    let count = line.prefix(while: { $0 == "#" }).count
    guard (1...6).contains(count) else { return nil }
    let end = line.index(line.startIndex, offsetBy: count)
    return end == line.endIndex || line[end].isWhitespace ? count : nil
}

private func setextLevel(_ source: String) -> Int? {
    let trimmed = source.trimmingCharacters(in: .whitespaces)
    guard trimmed.count >= 1 else { return nil }
    if trimmed.allSatisfy({ $0 == "=" }) { return 1 }
    if trimmed.allSatisfy({ $0 == "-" }) { return 2 }
    return nil
}

/// Asked of every line on every parse, so prose is turned away at its first character without
/// copying the line. Leading indentation needs no trimming: every whitespace character is skipped.
private func isThematicBreak(_ source: String) -> Bool {
    guard let first = source.first(where: { !$0.isWhitespace }), first == "-" || first == "*" || first == "_" else {
        return false
    }
    var count = 0
    for character in source where !character.isWhitespace {
        guard character == first else { return false }
        count += 1
    }
    return count >= 3
}

private func quoteContent(_ source: String) -> String? {
    let line = trimUpToThreeSpaces(source)
    guard line.first == ">" else { return nil }
    var content = line.dropFirst()
    if content.first == " " { content = content.dropFirst() }
    return String(content)
}

private func listMarker(_ source: String) -> ListMarker? {
    // A rule wins over a list item when a line could be read as either, which is the only thing
    // that keeps `- - -` from becoming a bullet holding a bullet holding a dash.
    guard !isThematicBreak(source) else { return nil }
    let indent = leadingSpaces(source)
    guard indent <= 3 || indent > 0 else { return nil }
    let line = dropLeadingColumns(source, indent)
    guard !line.isEmpty else { return nil }
    if let first = line.first, "-*+".contains(first) {
        let after = line.dropFirst()
        guard after.first?.isWhitespace == true else { return nil }
        let spaces = after.prefix(while: { $0.isWhitespace }).count
        return ListMarker(ordered: false, number: 1, indent: indent, contentOffset: indent + 1 + max(1, spaces), content: String(after.dropFirst(spaces)))
    }
    let digits = line.prefix(while: { $0.isNumber })
    guard !digits.isEmpty, digits.count <= 9 else { return nil }
    let markerIndex = line.index(line.startIndex, offsetBy: digits.count)
    guard markerIndex < line.endIndex, line[markerIndex] == "." || line[markerIndex] == ")" else { return nil }
    let afterMarker = line.index(after: markerIndex)
    guard afterMarker < line.endIndex, line[afterMarker].isWhitespace else { return nil }
    let remainder = line[afterMarker...]
    let spaces = remainder.prefix(while: { $0.isWhitespace }).count
    return ListMarker(ordered: true, number: Int(digits) ?? 1, indent: indent, contentOffset: indent + digits.count + 1 + max(1, spaces), content: String(remainder.dropFirst(spaces)))
}

private func taskContent(_ lines: [String], allowedSchemes: Set<String>) -> (checked: Bool, inline: [MarkdownInline])? {
    guard let first = lines.first, first.count >= 3, first.first == "[" else { return nil }
    let chars = Array(first.prefix(3))
    guard chars[2] == "]", chars[1] == " " || chars[1] == "x" || chars[1] == "X" else { return nil }
    var content = String(first.dropFirst(3))
    if content.first == " " { content.removeFirst() }
    if lines.count > 1 { content += "\n" + lines.dropFirst().joined(separator: "\n") }
    return (chars[1] != " ", InlineParser.parse(content, allowedSchemes: allowedSchemes))
}

private func tableAlignments(_ source: String) -> [TableAlignment]? {
    let cells = tableCells(source)
    guard !cells.isEmpty else { return nil }
    let trimmedSource = source.trimmingCharacters(in: .whitespaces)
    let hasBorderPipes = trimmedSource.hasPrefix("|") && trimmedSource.hasSuffix("|")
    let minimumSeparatorLength = hasBorderPipes ? 1 : 3
    var result: [TableAlignment] = []
    for cell in cells {
        let trimmed = cell.trimmingCharacters(in: .whitespaces)
        let leading = trimmed.hasPrefix(":")
        let trailing = trimmed.hasSuffix(":")
        let core = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        // Three characters of separator, counting the colons, unless the line is fenced by pipes
        // at both ends. A shorter rule than that is far more often a sentence with pipes in it
        // than a table, and the width check below is not enough on its own. A fenced `| - | - |`
        // is what Claude writes, and GFM accepts one dash, so it gets through: the header width
        // check still has to match. Counting the colons is what lets `:-:` and `--:` through.
        guard trimmed.count >= minimumSeparatorLength, !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
        result.append(leading && trailing ? .center : (trailing ? .trailing : .leading))
    }
    return result
}

private func tableCells(_ source: String) -> [String] {
    var line = source.trimmingCharacters(in: .whitespaces)
    if line.hasPrefix("|") { line.removeFirst() }
    if line.hasSuffix("|") && !line.hasSuffix("\\|") { line.removeLast() }
    var cells: [String] = []
    var current = ""
    var escaped = false
    for character in line {
        if escaped {
            current.append(character)
            escaped = false
        } else if character == "\\" {
            escaped = true
            current.append(character)
        } else if character == "|" {
            cells.append(current.trimmingCharacters(in: .whitespaces))
            current = ""
        } else {
            current.append(character)
        }
    }
    if escaped { current.append("\\") }
    cells.append(current.trimmingCharacters(in: .whitespaces))
    return cells
}

private enum InlineParser {
    private static let cache = MarkdownInlineCache()

    static func parseLines(_ lines: [String], allowedSchemes: Set<String>) -> [MarkdownInline] {
        var output: [MarkdownInline] = []
        for (offset, raw) in lines.enumerated() {
            var line = raw
            var hardBreak = false
            if line.hasSuffix("\\") {
                line.removeLast()
                hardBreak = true
            } else if line.hasSuffix("  ") {
                while line.last == " " { line.removeLast() }
                hardBreak = true
            }
            output += parse(line, allowedSchemes: allowedSchemes)
            if offset < lines.count - 1 { output.append(hardBreak ? .lineBreak : .text(" ")) }
        }
        return coalesced(output)
    }

    static func parse(_ source: String, allowedSchemes: Set<String>) -> [MarkdownInline] {
        cache.value(for: source, allowedSchemes: allowedSchemes) {
            var scanner = Scanner(source, allowedSchemes: allowedSchemes)
            return coalesced(scanner.run())
        }
    }

    /// The scanner emits plain text a character at a time. Joined in one buffer, because rebuilding
    /// the last run for each character copied the whole run again every time.
    private static func coalesced(_ input: [MarkdownInline]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        var pending = ""
        var hasPending = false
        for value in input {
            if case let .text(text) = value {
                pending += text
                hasPending = true
                continue
            }
            if hasPending { result.append(.text(pending)) }
            pending = ""
            hasPending = false
            result.append(value)
        }
        if hasPending { result.append(.text(pending)) }
        return result
    }

    private struct Scanner {
        let source: String
        let allowedSchemes: Set<String>
        var cursor: String.Index

        init(_ source: String, allowedSchemes: Set<String>) {
            self.allowedSchemes = allowedSchemes
            self.source = source
            cursor = source.startIndex
        }

        mutating func run() -> [MarkdownInline] {
            var result: [MarkdownInline] = []
            while cursor < source.endIndex {
                let previous = cursor
                if consumeEscape(into: &result)
                    || consumeCode(into: &result)
                    || consumeImage(into: &result)
                    || consumeLink(into: &result)
                    || consumeAutolink(into: &result)
                    || consumeDelimited("**", make: MarkdownInline.strong, into: &result)
                    || consumeDelimited("__", make: MarkdownInline.strong, into: &result)
                    || consumeDelimited("~~", make: MarkdownInline.strikethrough, into: &result)
                    || consumeDelimited("*", make: MarkdownInline.emphasis, into: &result)
                    || consumeDelimited("_", make: MarkdownInline.emphasis, into: &result)
                    || consumeBareURL(into: &result) {
                } else {
                    result.append(.text(String(source[cursor])))
                    cursor = source.index(after: cursor)
                }
                if cursor <= previous { cursor = source.index(after: previous) }
            }
            return result
        }

        mutating func consumeEscape(into result: inout [MarkdownInline]) -> Bool {
            guard source[cursor] == "\\" else { return false }
            let next = source.index(after: cursor)
            guard next < source.endIndex, source[next].isPunctuation else { return false }
            result.append(.text(String(source[next])))
            cursor = source.index(after: next)
            return true
        }

        mutating func consumeCode(into result: inout [MarkdownInline]) -> Bool {
            guard source[cursor] == "`" else { return false }
            let count = source[cursor...].prefix(while: { $0 == "`" }).count
            let marker = String(repeating: "`", count: count)
            let contentStart = source.index(cursor, offsetBy: count)
            guard let close = source.range(of: marker, range: contentStart..<source.endIndex) else { return false }
            var content = String(source[contentStart..<close.lowerBound]).replacingOccurrences(of: "\n", with: " ")
            if content.hasPrefix(" "), content.hasSuffix(" "), content.trimmingCharacters(in: .whitespaces).isEmpty == false {
                content.removeFirst(); content.removeLast()
            }
            result.append(.code(content))
            cursor = close.upperBound
            return true
        }

        mutating func consumeLink(into result: inout [MarkdownInline]) -> Bool {
            guard source[cursor] == "[", let closeText = closingBracket(from: source.index(after: cursor)) else { return false }
            let openURL = source.index(after: closeText)
            guard openURL < source.endIndex, source[openURL] == "(", let closeURL = unescaped(")", from: source.index(after: openURL)) else { return false }
            let text = String(source[source.index(after: cursor)..<closeText])
            let url = String(source[source.index(after: openURL)..<closeURL]).trimmingCharacters(in: .whitespaces)
            guard !url.isEmpty else { return false }
            result.append(.link(text: InlineParser.parse(text, allowedSchemes: allowedSchemes), url: url))
            cursor = source.index(after: closeURL)
            return true
        }

        /// Taken before `consumeLink`, which would otherwise read the brackets and leave the `!`
        /// standing in front of them as text. A title after the address (`"like this"`) is dropped.
        mutating func consumeImage(into result: inout [MarkdownInline]) -> Bool {
            guard source[cursor] == "!" else { return false }
            let open = source.index(after: cursor)
            guard open < source.endIndex, source[open] == "[",
                  let closeText = unescaped("]", from: source.index(after: open)) else { return false }
            let openURL = source.index(after: closeText)
            guard openURL < source.endIndex, source[openURL] == "(",
                  let closeURL = unescaped(")", from: source.index(after: openURL)) else { return false }
            let target = source[source.index(after: openURL)..<closeURL].trimmingCharacters(in: .whitespaces)
            let url = target.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
            guard !url.isEmpty else { return false }
            let alt = String(source[source.index(after: open)..<closeText])
            result.append(.image(alt: alt, url: url.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))))
            cursor = source.index(after: closeURL)
            return true
        }

        mutating func consumeAutolink(into result: inout [MarkdownInline]) -> Bool {
            guard source[cursor] == "<", let close = source[cursor...].firstIndex(of: ">") else { return false }
            let start = source.index(after: cursor)
            let value = String(source[start..<close])
            guard let link = LinkScan.links(in: value, allowedSchemes: allowedSchemes).first,
                  link.text == value else { return false }
            result.append(.link(text: [.text(value)], url: link.url))
            cursor = source.index(after: close)
            return true
        }

        mutating func consumeDelimited(_ marker: String, make: ([MarkdownInline]) -> MarkdownInline, into result: inout [MarkdownInline]) -> Bool {
            // Asked at every character for each marker: the generic prefix test only once the
            // first character matches.
            guard source[cursor] == marker.first, source[cursor...].hasPrefix(marker) else { return false }
            let contentStart = source.index(cursor, offsetBy: marker.count)
            guard contentStart < source.endIndex, let close = source.range(of: marker, range: contentStart..<source.endIndex)?.lowerBound, close > contentStart else { return false }
            result.append(make(InlineParser.parse(String(source[contentStart..<close]), allowedSchemes: allowedSchemes)))
            cursor = source.index(close, offsetBy: marker.count)
            return true
        }

        /// An address written as itself, with no brackets of any kind around it.
        ///
        /// The rules are `LinkScan`'s rather than this parser's, so a bare address reads the same
        /// way in an agent's answer and in the user's own bubble, which is drawn as plain text and
        /// never comes through here. This runs last in the chain, after the code span, so a
        /// backticked address has already been taken out of the line before it is asked about.
        mutating func consumeBareURL(into result: inout [MarkdownInline]) -> Bool {
            guard let link = LinkScan.link(in: source, at: cursor, allowedSchemes: allowedSchemes) else { return false }
            result.append(.link(text: [.text(link.text)], url: link.url))
            cursor = link.range.upperBound
            return true
        }

        /// The `]` that closes a link's text, counting brackets opened inside it, so the image in
        /// `[![badge](badge.svg)](https://ci)` stays inside the link rather than ending it.
        func closingBracket(from start: String.Index) -> String.Index? {
            var position = start
            var escaped = false
            var depth = 0
            while position < source.endIndex {
                let character = source[position]
                if !escaped {
                    if character == "[" { depth += 1 }
                    if character == "]" {
                        if depth == 0 { return position }
                        depth -= 1
                    }
                }
                escaped = character == "\\" && !escaped
                position = source.index(after: position)
            }
            return nil
        }

        func unescaped(_ character: Character, from start: String.Index) -> String.Index? {
            var position = start
            var escaped = false
            while position < source.endIndex {
                if source[position] == character && !escaped { return position }
                if source[position] == "\\" && !escaped { escaped = true } else { escaped = false }
                position = source.index(after: position)
            }
            return nil
        }
    }
}

private func isBlank(_ line: String) -> Bool {
    line.allSatisfy(\.isWhitespace)
}

private func leadingSpaces(_ line: String) -> Int {
    var count = 0
    for character in line {
        if character == " " {
            count += 1
        } else if character == "\t" {
            count += 4
        } else {
            break
        }
    }
    return count
}

private func dropLeadingColumns(_ line: String, _ columns: Int) -> String {
    var consumed = 0
    var position = line.startIndex
    while position < line.endIndex, consumed < columns {
        if line[position] == " " { consumed += 1 } else if line[position] == "\t" { consumed += 4 } else { break }
        position = line.index(after: position)
    }
    return String(line[position...])
}

private func trimUpToThreeSpaces(_ line: String) -> String {
    dropLeadingColumns(line, min(3, leadingSpaces(line)))
}
