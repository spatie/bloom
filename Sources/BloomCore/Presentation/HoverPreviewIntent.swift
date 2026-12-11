/// Hover + Space is deliberate; continuing to type with the pointer resting on a file is not.
/// Any other key disarms preview until the pointer moves again, without moving editor focus.
///
/// That alone missed a draft picked up again: write half a sentence, look at a screenshot in the
/// chat, go on with a space. The pointer has moved and the space is the first key since, so it
/// opened the screenshot. `isWritingDraft` says the keyboard is in a draft that has text, where a
/// space is the next character. An empty draft has no sentence to go on with and keeps the preview.
public struct HoverPreviewIntent {
    private var isArmed = true

    public init() {}

    public mutating func keyPressed(
        keyCode: UInt16,
        hasModifiers: Bool,
        isRepeat: Bool,
        pointerMoved: Bool,
        isOverFile: Bool,
        isWritingDraft: Bool,
        hasSheet: Bool
    ) -> Bool {
        if pointerMoved { isArmed = true }
        guard keyCode == 49, !hasModifiers, !isWritingDraft else { isArmed = false; return false }
        return isArmed && !isRepeat && isOverFile && !hasSheet
    }
}
