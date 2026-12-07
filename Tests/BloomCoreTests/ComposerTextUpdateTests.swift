import Testing
@testable import BloomCore

@Suite("Composer text synchronisation")
struct ComposerTextUpdateTests {
    @Test("a stale binding must not replace a native edit", arguments: ["Hello bworld", "Hello big world"])
    func staleBinding(displayed: String) {
        #expect(!ComposerTextUpdate.shouldReplace(
            previous: "Hello world", incoming: "Hello world", displayed: displayed
        ))
    }

    @Test("acknowledging an edit must not rewrite the matching text")
    func acknowledgement() {
        #expect(!ComposerTextUpdate.shouldReplace(
            previous: "Hello world", incoming: "Hello big world", displayed: "Hello big world"
        ))
    }

    @Test("a different draft is a programmatic replacement", arguments: ["", "Another conversation"])
    func replacement(incoming: String) {
        #expect(ComposerTextUpdate.shouldReplace(
            previous: "Hello world", incoming: incoming, displayed: "Hello big world"
        ))
    }
}
