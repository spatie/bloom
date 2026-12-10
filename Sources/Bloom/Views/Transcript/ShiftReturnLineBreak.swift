import AppKit
import SwiftUI

extension View {
    /// Makes Shift+Return a line break in a `TextField(axis: .vertical)`, wherever the caret is.
    ///
    /// The field has a submit gesture on bare Return (`onKeyPress` or `onSubmit`), and nothing
    /// guarantees the native control turns a shifted Return into a newline rather than into the
    /// same submit. The field editor has a command for exactly this, so it is sent to the first
    /// responder: the break is the text system's own edit, at the caret, and undoable. Never put
    /// this on a `SecureField`, where a newline would end up inside a secret.
    func shiftReturnInsertsLineBreak() -> some View {
        onKeyPress(keys: [.return]) { press in
            guard press.modifiers == .shift else { return .ignored }
            let sent = NSApp.sendAction(
                #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil
            )
            return sent ? .handled : .ignored
        }
    }
}
