import Testing
@testable import BloomCore

@Suite("Home rows skip the diff only when nothing drawn changed")
struct HomeListRowsDiffTests {
    @Test func twoHiddenListsAreUnchangedWhateverTheirContent() {
        #expect(HomeListRowsDiff.isUnchanged(wasPresented: false, isPresented: false) { false })
    }

    @Test func showingTheListAgainIsAlwaysAChange() {
        #expect(!HomeListRowsDiff.isUnchanged(wasPresented: false, isPresented: true) { true })
        #expect(!HomeListRowsDiff.isUnchanged(wasPresented: true, isPresented: false) { true })
    }

    @Test func aShownListIsComparedByContent() {
        #expect(HomeListRowsDiff.isUnchanged(wasPresented: true, isPresented: true) { true })
        #expect(!HomeListRowsDiff.isUnchanged(wasPresented: true, isPresented: true) { false })
    }
}
