import AppKit
import BloomCore
import SwiftUI

/// Opens a question card's Other row, in an unshown window beside a composer holding the keyboard,
/// and checks the Other field is what holds it afterwards. Twice: once through a click on the word
/// Other, which its text view takes the keyboard for, and once through the row's action alone,
/// which a click beside the word triggers with the composer still holding it. No key events,
/// application activation or user drafts are involved: the click is handed to the view directly.
///
/// `Bloom --question-focus-probe <out.json>`. See `AgentQuestionCard.otherRow` for the bug.
@MainActor
enum QuestionFocusProbe {
    private static let harness = ProbeHarness(subject: "question-focus")
    static var isRequested: Bool { harness.isRequested }

    static func schedule() {
        Task { @MainActor in await run() }
    }

    private struct Scene: View {
        let ask: PermissionAsk
        @State private var text = ""
        @State private var caret = 0
        @State private var isFocused = true

        var body: some View {
            VStack {
                AgentQuestionCard(ask: ask, decision: nil)
                ComposerTextEditor(
                    text: $text, caret: $caret, isFocused: $isFocused,
                    onHeightChange: { _ in }, onKey: { _ in false }, onAttach: { _, _ in false }
                )
            }
            .padding()
        }
    }

    /// One ask per scenario, because a card's draft outlives the card and an Other row opened by
    /// the first would already be open for the second.
    private static func ask(_ scenario: String) -> PermissionAsk { PermissionAsk(
        requestID: scenario, toolName: "AskUserQuestion", toolUseID: scenario,
        input: .object(["questions": .array([.object([
            "question": .string("Which one?"),
            "multiSelect": .bool(false),
            "options": .array([
                .object(["label": .string("First"), "description": .string("The first")]),
                .object(["label": .string("Second"), "description": .string("The second")]),
            ]),
        ])])])
    ) }

    private static func run() async {
        _ = await harness.window()
        var failures: [String] = []
        var checks = 0
        func check(_ condition: Bool, _ message: String) {
            checks += 1
            if !condition { failures.append(message) }
        }

        for scenario in ["word", "row"] {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            let host = NSHostingView(rootView: Scene(ask: ask("question-focus-\(scenario)")))
            window.contentView = host
            window.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(300))
            check(window.firstResponder is ComposerTextView, "\(scenario): the composer did not hold the keyboard")

            guard let other = views(of: LinkTextView.self, in: host)
                .first(where: { $0.string == AgentQuestionnaire.otherLabel }) else {
                check(false, "\(scenario): the card drew no Other row")
                continue
            }
            if scenario == "word" { click(other, in: window) } else { other.onPlainClick?() }
            try? await Task.sleep(for: .milliseconds(300))
            let editor = window.firstResponder as? NSTextView
            check(
                editor?.isFieldEditor == true && editor?.delegate is NSTextField,
                "\(scenario): the Other field did not take the keyboard: \(String(describing: window.firstResponder))"
            )
            check(!window.isKeyWindow && !window.isVisible, "probe unexpectedly showed or activated its window")
        }
        harness.write(.object([
            "checks": .integer(checks), "passed": .bool(failures.isEmpty),
            "failures": .strings(failures),
        ]))
        exit(failures.isEmpty ? 0 : 1)
    }

    private static func click(_ view: NSView, in window: NSWindow) {
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return }
        view.mouseDown(with: event)
    }

    private static func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        if let match = view as? T { found.append(match) }
        for child in view.subviews { found += views(of: type, in: child) }
        return found
    }
}
