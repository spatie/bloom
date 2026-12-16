import Testing
@testable import BloomCore

struct HoverPreviewIntentTests {
    @Test func hoverSpacePreviewsButTypingDisarmsUntilPointerMoves() {
        var intent = HoverPreviewIntent()
        let first = intent.keyPressed(
            keyCode: 49, hasModifiers: false, isRepeat: false,
            pointerMoved: true, isOverFile: true, isWritingDraft: false, hasSheet: false
        )
        #expect(first)
        let letter = intent.keyPressed(
            keyCode: 0, hasModifiers: false, isRepeat: false,
            pointerMoved: false, isOverFile: true, isWritingDraft: false, hasSheet: false
        )
        #expect(!letter)
        let typedSpace = intent.keyPressed(
            keyCode: 49, hasModifiers: false, isRepeat: false,
            pointerMoved: false, isOverFile: true, isWritingDraft: false, hasSheet: false
        )
        #expect(!typedSpace)
        let deliberatePreview = intent.keyPressed(
            keyCode: 49, hasModifiers: false, isRepeat: false,
            pointerMoved: true, isOverFile: true, isWritingDraft: false, hasSheet: false
        )
        #expect(deliberatePreview)
    }

    @Test func aSpaceThatGoesOnWithADraftIsTypedEvenRightAfterThePointerMoved() {
        var intent = HoverPreviewIntent()
        let continuing = intent.keyPressed(
            keyCode: 49, hasModifiers: false, isRepeat: false,
            pointerMoved: true, isOverFile: true, isWritingDraft: true, hasSheet: false
        )
        #expect(!continuing)
        // It was typing like any other key, so it disarms: clearing the draft does not turn the
        // next space into a preview while the pointer rests.
        let resting = intent.keyPressed(
            keyCode: 49, hasModifiers: false, isRepeat: false,
            pointerMoved: false, isOverFile: true, isWritingDraft: false, hasSheet: false
        )
        #expect(!resting)
        let emptyDraft = intent.keyPressed(
            keyCode: 49, hasModifiers: false, isRepeat: false,
            pointerMoved: true, isOverFile: true, isWritingDraft: false, hasSheet: false
        )
        #expect(emptyDraft)
    }

    @Test(arguments: ["other key", "modifier", "repeat", "outside file", "sheet"])
    func unrelatedInputDoesNotOpenPreview(_ reason: String) {
        var intent = HoverPreviewIntent()
        let opens = intent.keyPressed(
            keyCode: reason == "other key" ? 0 : 49,
            hasModifiers: reason == "modifier", isRepeat: reason == "repeat", pointerMoved: true,
            isOverFile: reason != "outside file", isWritingDraft: false, hasSheet: reason == "sheet"
        )
        #expect(!opens)
    }
}
