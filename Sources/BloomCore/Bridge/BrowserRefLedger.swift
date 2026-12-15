import Foundation

/// The numbers `browser_snapshot` may hand out, and the promise that none is handed out twice.
///
/// **Held outside the page, because the page is what forgets.** The count used to live in Bloom's
/// content world and started again at one with every snapshot, so `e2` meant whatever was second
/// on the latest outline. That was survivable while a model read each outline before acting on it.
/// `browser_batch` writes every reference down before any of them is used, so a batch that clicked
/// a link, took a snapshot and filled in `e2` would have filled in a field nobody had named, and
/// reported success. agent-browser never reuses a number, and neither does this.
///
/// One ledger covers every pane rather than one each, so a reference from one browser cannot name
/// an element of another when a closed tab has moved the pane numbers along.
public struct BrowserRefLedger: Sendable, Equatable {
    /// The lowest number nobody has been given.
    public private(set) var next = 1

    public init() {}

    /// Sets numbers aside for one snapshot, before it is known how many it needs.
    ///
    /// Two snapshots can be in flight at once, in two panes or two workspaces, and each has to be
    /// told where to start before either has answered.
    public mutating func reserve(_ count: Int) -> Range<Int> {
        let reserved = next..<(next + count)
        next = reserved.upperBound
        return reserved
    }

    /// Takes back what a snapshot set aside and did not use, so the numbers stay short. Only while
    /// it was the last to reserve: after that, the numbers above belong to somebody else.
    public mutating func release(_ reserved: Range<Int>, from unused: Int) {
        guard next == reserved.upperBound, reserved.contains(unused) else { return }
        next = unused
    }

    /// Whether any snapshot could have given this reference out. False is a number the caller
    /// made up, which deserves a different sentence from one whose page has gone.
    public func hasIssued(_ ref: BrowserElementRef) -> Bool { ref.number < next }
}
