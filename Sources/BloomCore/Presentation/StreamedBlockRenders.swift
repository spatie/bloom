import Foundation

/// The rendering of a streamed answer's blocks, kept from one delta to the next.
///
/// A delta only ever changes the answer's last block or adds one after it, yet every finished
/// paragraph was rendered again on each delta: with paragraphs in the scroll lab, a 15,000
/// character answer spent a tenth of the main thread rebuilding text that had not changed. The
/// leading blocks equal to the last call's keep their rendering, and only the rest is made.
public struct StreamedBlockRenders<Block: Equatable, Context: Equatable, Rendered> {
    private var context: Context?
    private var entries: [(block: Block, rendered: Rendered)] = []

    public init() {}

    /// One rendering per block, in order. A different context, a font size or a measure, renders
    /// every block again.
    public mutating func render(
        _ blocks: [Block], in context: Context, make: (Block) -> Rendered
    ) -> [Rendered] {
        if self.context != context {
            entries.removeAll()
            self.context = context
        }
        let kept = zip(entries, blocks).prefix { entry, block in entry.block == block }.count
        entries.removeSubrange(kept...)
        for block in blocks[kept...] {
            entries.append((block, make(block)))
        }
        return entries.map(\.rendered)
    }
}
