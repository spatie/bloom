import Foundation

/// One command of a `browser_batch`, as agent-browser writes it: `["fill", "@e2", "hello"]`.
///
/// **agent-browser's spelling rather than a tool name and an object of arguments**, because the
/// models that will call this have seen a great many of its batches and none of ours. What a
/// command may say is still exactly what the single tools may say: every argument goes through the
/// parser its own tool uses, so a batch cannot open an address, type a length or wait a time that
/// the tool itself would have refused.
public struct BrowserBatchCommand: Sendable, Equatable {
    /// The command and its arguments, as they arrived.
    public let words: [String]

    public init(_ words: [String]) {
        self.words = words
    }

    public enum Verb: String, Sendable, CaseIterable {
        case open, reload, snapshot, click, fill, press, wait, text, read, scroll, screenshot
        case console, network

        /// agent-browser's other names for the same thing, and Bloom's own.
        private static let aliases: [String: Verb] = ["go": .open, "goto": .open, "navigate": .open, "key": .press]

        init?(spelled word: String) {
            guard let verb = Verb(rawValue: word) ?? Self.aliases[word] else { return nil }
            self = verb
        }

        /// The tool that does the same thing on its own, which is what a person grants.
        public var toolName: String {
            switch self {
            case .open: BrowserPaneToolName.go
            case .reload: BrowserPaneToolName.reload
            case .snapshot: BrowserPaneToolName.snapshot
            case .click: BrowserPaneToolName.click
            case .fill: BrowserPaneToolName.fill
            case .press: BrowserPaneToolName.press
            case .wait: BrowserPaneToolName.wait
            case .text: BrowserPaneToolName.text
            case .read: BrowserPaneToolName.read
            case .scroll: BrowserPaneToolName.scroll
            case .screenshot: BrowserPaneToolName.screenshot
            case .console: BrowserPaneToolName.console
            case .network: BrowserPaneToolName.network
            }
        }
    }

    public var verb: Verb? { words.first.flatMap(Verb.init(spelled:)) }

    /// The whole command on one line, which is what a person is shown before they allow it. Quoted
    /// where a space or a line break would make two arguments, or two commands, look like one.
    public var line: String { words.map(Self.quoted).joined(separator: " ") }

    /// How an answer refers to the command. Never what was typed into a field, which can be a
    /// password, and which the caller already has.
    var label: String {
        guard let verb else { return "'\(String((words.first ?? "").prefix(Self.labelLimit)))'" }
        let shown = verb == .fill ? Array(words.prefix(2)) : words
        return String(BrowserBatchCommand(shown).line.prefix(Self.labelLimit))
    }

    private static let labelLimit = 120

    private static func quoted(_ word: String) -> String {
        let isPlain = !word.isEmpty && word.allSatisfy { !$0.isWhitespace && $0 != "\"" && $0 != "\\" }
        return isPlain ? word : JSONValue.string(word).compactJSON
    }

    // MARK: - Reading the batch

    /// The most commands one batch may hold. A person reads all of them before saying yes.
    public static let limit = 50

    /// Reads the `commands` argument, or says why it is not one. Only the shape is judged here: a
    /// command nobody knows is a failure of that command, in its turn, as it is in agent-browser.
    static func list(_ raw: JSONValue?) -> Result<[BrowserBatchCommand], PaneRefusal> {
        let shape = "'commands' is a list of commands, each a list of strings, such as "
            + "[[\"click\", \"@e1\"], [\"fill\", \"@e2\", \"hello\"]]."
        guard case .array(let items)? = raw, !items.isEmpty else { return .failure(PaneRefusal(shape)) }
        guard items.count <= limit else {
            return .failure(PaneRefusal("A batch is at most \(limit) commands. Nothing was run."))
        }
        var commands: [BrowserBatchCommand] = []
        for item in items {
            guard case .array(let values) = item, !values.isEmpty else { return .failure(PaneRefusal(shape)) }
            let words = values.compactMap(\.stringValue)
            guard words.count == values.count else { return .failure(PaneRefusal(shape)) }
            commands.append(BrowserBatchCommand(words))
        }
        return .success(commands)
    }

    // MARK: - Reading one command

    /// What the window should be asked to do, or why this is not something it can be asked.
    func command(on browser: Int?) -> Result<BrowserPaneCommand, PaneRefusal> {
        guard let verb else { return .failure(PaneRefusal(unknown)) }
        let arguments = Array(words.dropFirst())
        switch verb {
        case .open:
            return atMost(1, arguments).flatMap { BrowserGoTool.address($0.first) }.map { .go(browser, $0) }
        case .reload:
            return atMost(0, arguments).map { _ in .reload(browser) }
        case .snapshot:
            let extra = arguments.filter { !Self.snapshotFlags.contains($0) }
            return atMost(0, extra).map { _ in .snapshot(browser) }
        case .click:
            return atMost(1, arguments).flatMap { reference($0.first) }.map { .click(browser, $0) }
        case .fill:
            let text = arguments.count > 1 ? JSONValue.string(arguments.dropFirst().joined(separator: " ")) : nil
            return reference(arguments.first).flatMap { ref in
                BrowserFillText.parse(text).map { .fill(browser, ref, $0) }
            }
        case .press:
            return atMost(2, arguments).flatMap { press($0, on: browser) }
        case .wait:
            return wait(arguments).map { .wait(browser, $0) }
        case .text:
            return atMost(0, arguments).map { _ in .text(browser) }
        case .read:
            return atMost(0, arguments).map { _ in .read(browser) }
        case .scroll:
            return atMost(2, arguments).flatMap(scroll).map { .scroll(browser, $0) }
        case .screenshot:
            return atMost(0, arguments).map { _ in .screenshot(browser) }
        case .console:
            let extra = arguments.filter { !Self.consoleFlags.contains($0) }
            return atMost(0, extra).map { _ in
                .console(browser, BrowserConsoleRequest(
                    errorsOnly: arguments.contains("--errors"), clear: arguments.contains("--clear")
                ))
            }
        case .network:
            return atMost(1, arguments).map { .network(browser, $0.first) }
        }
    }

    /// Taken and not needed: Bloom's outline is already the short one these ask agent-browser for.
    private static let snapshotFlags: Set<String> = ["-i", "--interactive", "-c", "--compact"]
    private static let consoleFlags: Set<String> = ["--errors", "--clear"]

    private var unknown: String {
        if words.first == "batch" { return "A batch cannot hold another batch." }
        return "Unknown command. A batch takes "
            + Verb.allCases.map(\.rawValue).joined(separator: ", ") + "."
    }

    /// An argument nobody reads is an argument the caller believes in, so it is refused.
    private func atMost(_ count: Int, _ arguments: [String]) -> Result<[String], PaneRefusal> {
        guard arguments.count > count else { return .success(arguments) }
        return .failure(
            PaneRefusal("'\(arguments[count].prefix(Self.labelLimit))' is not something this command takes.")
        )
    }

    private func reference(_ raw: String?) -> Result<BrowserElementRef, PaneRefusal> {
        BrowserElementRef.parse(raw, tool: words.first ?? "")
    }

    private func press(_ arguments: [String], on browser: Int?) -> Result<BrowserPaneCommand, PaneRefusal> {
        BrowserKey.parse(arguments.first).flatMap { key in
            guard arguments.count > 1 else { return .success(.press(browser, nil, key)) }
            return reference(arguments[1]).map { .press(browser, $0, key) }
        }
    }

    private func scroll(_ arguments: [String]) -> Result<BrowserScroll, PaneRefusal> {
        let pages = arguments.dropFirst().first.map { word in
            Double(word).map(JSONValue.number) ?? .string(word)
        }
        return BrowserScroll.parse(direction: arguments.first ?? "down", pages: pages)
    }

    /// `wait`, `wait "#done"`, `wait --text Saved`, `wait --url /orders`, `wait --load`, each with
    /// an optional `--timeout` in milliseconds, which is agent-browser's unit and not
    /// `browser_wait`'s.
    private func wait(_ arguments: [String]) -> Result<BrowserWait, PaneRefusal> {
        var found: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let word = arguments[index]
            let value = index + 1 < arguments.count ? arguments[index + 1] : nil
            switch word {
            case "--text", "--url", "--timeout":
                guard let value else { return .failure(PaneRefusal("'\(word)' needs a value after it.")) }
                found[word] = value
                index += 2
            case "--load":
                guard value == nil || value == "load" || value == "--timeout" else {
                    return .failure(PaneRefusal("Bloom waits for the page to load, and for no other state."))
                }
                index += value == "load" ? 2 : 1
            default:
                guard !word.hasPrefix("-"), !word.hasPrefix("@"), Double(word) == nil, found["selector"] == nil else {
                    return .failure(
                        PaneRefusal(
                            "Bloom waits for a CSS selector, --text, --url or --load, with an optional "
                                + "--timeout in milliseconds. It does not wait for '\(word.prefix(Self.labelLimit))'."
                        )
                    )
                }
                found["selector"] = word
                index += 1
            }
        }
        // agent-browser takes a glob here and Bloom looks for a part of the address, so the stars
        // at the ends of "**/orders" are what Bloom does anyway. One in the middle is not.
        let url = found["--url"]?.trimmingCharacters(in: CharacterSet(charactersIn: "*"))
        guard url?.contains("*") != true else {
            return .failure(PaneRefusal("Bloom waits for a part of the address, so '--url' takes no * inside it."))
        }
        var timeout: JSONValue?
        if let raw = found["--timeout"] {
            timeout = Double(raw).map { .number($0 / Self.millisecondsPerSecond) } ?? .string(raw)
        }
        return BrowserWait.parse(
            selector: found["selector"],
            text: found["--text"],
            url: url,
            timeout: timeout
        )
    }

    private static let millisecondsPerSecond = 1_000.0
}
