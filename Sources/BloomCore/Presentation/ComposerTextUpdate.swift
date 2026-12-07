/// Distinguishes a new draft from a binding still carrying the value before a native edit.
/// A selection report can update the embedded composer before its outer SwiftUI graph has
/// supplied the new text. Comparing only against the editor then writes the old draft back,
/// followed by the new one, and TextKit's selection notifications move the caret to the end.
public enum ComposerTextUpdate {
    public static func shouldReplace(previous: String, incoming: String, displayed: String) -> Bool {
        incoming != previous && incoming != displayed
    }
}
