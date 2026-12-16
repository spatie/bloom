import Foundation
import Testing
@testable import BloomCore

@Suite("On hold order")
struct OnHoldOrderTests {
    private struct Held {
        let name: String
        let heldAt: Date?
    }

    private let older = Held(name: "Alpha", heldAt: Date(timeIntervalSince1970: 100))
    private let newer = Held(name: "Zulu", heldAt: Date(timeIntervalSince1970: 200))
    private let undated = Held(name: "Beta", heldAt: nil)

    private func names(_ order: OnHoldOrder, _ items: [Held]) -> [String] {
        order.sorted(items, name: \.name, heldAt: \.heldAt).map(\.name)
    }

    @Test func recentPutsTheLatestHoldFirstAndAnUndatedOneLast() {
        #expect(names(.recent, [undated, older, newer]) == ["Zulu", "Alpha", "Beta"])
    }

    @Test func nameSortsTheWayFinderDoes() {
        let tenth = Held(name: "Item 10", heldAt: nil)
        let second = Held(name: "item 2", heldAt: nil)
        #expect(names(.name, [newer, tenth, older, second]) == ["Alpha", "item 2", "Item 10", "Zulu"])
    }

    @Test func aTieFallsBackOnTheOtherKey() {
        let same = Date(timeIntervalSince1970: 300)
        let first = Held(name: "Bravo", heldAt: same)
        let second = Held(name: "Alpha", heldAt: same)
        #expect(names(.recent, [first, second]) == ["Alpha", "Bravo"])

        let earlier = Held(name: "Same", heldAt: Date(timeIntervalSince1970: 10))
        let later = Held(name: "Same", heldAt: Date(timeIntervalSince1970: 20))
        let sorted = OnHoldOrder.name.sorted([earlier, later], name: \.name, heldAt: \.heldAt)
        #expect(sorted.map(\.heldAt) == [later.heldAt, earlier.heldAt])
    }

    @Test func anUnknownStoredValueIsTheDefault() {
        #expect(OnHoldOrder(stored: nil) == .recent)
        #expect(OnHoldOrder(stored: "sideways") == .recent)
        #expect(OnHoldOrder(stored: "name") == .name)
    }

    @Test func aHoldIsStampedWhenItGoesOnAndKeptUntilItComesOff() {
        let then = Date(timeIntervalSince1970: 50)
        let now = Date(timeIntervalSince1970: 60)
        #expect(WorkspaceOnHoldMark.heldAt(wasOnHold: false, isOnHold: true, stamp: nil, now: now) == now)
        #expect(WorkspaceOnHoldMark.heldAt(wasOnHold: true, isOnHold: true, stamp: then, now: now) == then)
        #expect(WorkspaceOnHoldMark.heldAt(wasOnHold: true, isOnHold: false, stamp: then, now: now) == nil)
    }

    @Test func aConversationHoldReadsItsDateAndTheOldMarkAsTheDistantPast() {
        let date = Date(timeIntervalSince1970: 1_234)
        #expect(ConversationListing.heldAt(stored: ConversationListing.onHoldValue(date)) == date)
        #expect(ConversationListing.heldAt(stored: "1") == .distantPast)
        #expect(ConversationListing.heldAt(stored: "nonsense") == nil)
    }
}
