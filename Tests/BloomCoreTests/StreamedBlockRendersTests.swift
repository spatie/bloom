import Testing
@testable import BloomCore

@Suite("Streamed block renderings")
struct StreamedBlockRendersTests {
    private struct Recorder {
        var renders = StreamedBlockRenders<String, Int, String>()
        var made: [String] = []

        mutating func render(_ blocks: [String], context: Int = 1) -> [String] {
            var made: [String] = []
            let result = renders.render(blocks, in: context) { block in
                made.append(block)
                return block.uppercased()
            }
            self.made = made
            return result
        }
    }

    @Test("a growing last block is the only one rendered again")
    func growingLastBlock() {
        var recorder = Recorder()
        _ = recorder.render(["one", "tw"])
        let result = recorder.render(["one", "two"])
        #expect(result == ["ONE", "TWO"])
        #expect(recorder.made == ["two"])
    }

    @Test("a new block after the finished ones is the only one rendered")
    func addedBlock() {
        var recorder = Recorder()
        _ = recorder.render(["one", "two"])
        let result = recorder.render(["one", "two", "three"])
        #expect(result == ["ONE", "TWO", "THREE"])
        #expect(recorder.made == ["three"])
    }

    @Test("a block that changes renders it and every block after it")
    func changedMiddleBlock() {
        var recorder = Recorder()
        _ = recorder.render(["one", "two", "three"])
        let result = recorder.render(["one", "2", "three"])
        #expect(result == ["ONE", "2", "THREE"])
        #expect(recorder.made == ["2", "three"])
    }

    @Test("fewer blocks drops the renderings past them")
    func fewerBlocks() {
        var recorder = Recorder()
        _ = recorder.render(["one", "two", "three"])
        let result = recorder.render(["one"])
        #expect(result == ["ONE"])
        #expect(recorder.made.isEmpty)
    }

    @Test("a different context renders every block again")
    func changedContext() {
        var recorder = Recorder()
        _ = recorder.render(["one", "two"], context: 1)
        let result = recorder.render(["one", "two"], context: 2)
        #expect(result == ["ONE", "TWO"])
        #expect(recorder.made == ["one", "two"])
    }
}
