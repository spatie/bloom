import Testing
import Foundation
@testable import BloomCore

private let thread = "f34389ab-a88c-4d36-8ef2-b19ee8dc0d8d"
private let project = "-Users-me-work-tree"
private let subagent = "projects/\(project)/\(thread)/subagents/agent-a1.jsonl"
private let snapshot = "file-history/\(thread)/snapshot@v1"
private let meta = "projects/\(project)/\(thread)/subagents/agent-a1.meta.json"
private let running = "{\"agentType\":\"general-purpose\"}"
private let finished = "{\"agentType\":\"general-purpose\",\"finished\":true}"

private func write(_ text: String, to path: String) throws {
    try FileManager.default.createDirectory(
        atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true
    )
    try Data(text.utf8).write(to: URL(fileURLWithPath: path))
}

private func read(_ path: String) throws -> String {
    try String(contentsOfFile: path, encoding: .utf8)
}

/// A config directory holding one conversation, its subagent transcript and a file snapshot.
private func home(
    _ name: String,
    transcript: String = "{\"turn\":1}\n",
    agent: String = "{\"agent\":1}\n",
    fileBefore: String = "before"
) throws -> String {
    let home = TestScratch.unique(name)
    try write(transcript, to: "\(home)/projects/\(project)/\(thread).jsonl")
    try write(agent, to: "\(home)/\(subagent)")
    try write(fileBefore, to: "\(home)/\(snapshot)")
    return home
}

/// Every folder and file under `root`, with the files' bytes and nil for a folder, to show a home
/// came back as it was.
private func contents(of root: String) throws -> [String: Data?] {
    var found: [String: Data?] = [:]
    guard let walk = FileManager.default.enumerator(atPath: root) else { return found }
    for case let relative as String in walk {
        var bytes: Data?
        if walk.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
            bytes = try Data(contentsOf: URL(fileURLWithPath: "\(root)/\(relative)"))
        }
        // Not a subscript: assigning nil through one would remove the folder rather than record it.
        found.updateValue(bytes, forKey: relative)
    }
    return found
}

@Suite("Copying a Claude Code thread to another account", .scratchDirectory)
struct ClaudeThreadCopyTests {
    @Test func copiesTheTranscriptItsFolderAndItsFileHistory() throws {
        let source = try home("source")
        let target = TestScratch.unique("target")

        let changes = try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)

        #expect(!changes.isEmpty)
        #expect(try read("\(target)/projects/\(project)/\(thread).jsonl") == "{\"turn\":1}\n")
        #expect(try read("\(target)/\(subagent)") == "{\"agent\":1}\n")
        #expect(try read("\(target)/\(snapshot)") == "before")
        #expect(try read("\(source)/projects/\(project)/\(thread).jsonl") == "{\"turn\":1}\n")
    }

    /// Moving back: the account left behind holds the start of what the other one went on to write,
    /// in the transcript and in the subagent beside it, and lacks the files written since.
    @Test func carriesOnAnOlderCopyOfTheSameThread() throws {
        let source = try home(
            "source", transcript: "{\"turn\":1}\n{\"turn\":2}\n", agent: "{\"agent\":1}\n{\"agent\":2}\n"
        )
        try write("later", to: "\(source)/file-history/\(thread)/snapshot@v2")
        let target = try home("target")

        _ = try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)

        #expect(try read("\(target)/projects/\(project)/\(thread).jsonl") == "{\"turn\":1}\n{\"turn\":2}\n")
        #expect(try read("\(target)/\(subagent)") == "{\"agent\":1}\n{\"agent\":2}\n")
        #expect(try read("\(target)/file-history/\(thread)/snapshot@v2") == "later")
    }

    @Test(.tags(.destructive))
    func refusesATranscriptTheSourceDoesNotContinue() throws {
        let source = try home("source", transcript: "{\"turn\":1}\n{\"turn\":\"here\"}\n")
        let target = try home("target", transcript: "{\"turn\":1}\n{\"turn\":\"there\"}\n")
        let before = try contents(of: target)

        #expect(throws: ClaudeThreadCopy.Failure.conflict(
            file: "\(target)/projects/\(project)/\(thread).jsonl"
        )) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)
        }
        #expect(try contents(of: target) == before)
    }

    /// The transcript alone would have been carried on; a snapshot beside it says otherwise, and the
    /// refusal comes before the transcript is touched.
    @Test(.tags(.destructive))
    func refusesASubagentOrSnapshotTheSourceDoesNotContinue() throws {
        let source = try home("source", transcript: "{\"turn\":1}\n{\"turn\":2}\n", fileBefore: "here")
        let target = try home("target", fileBefore: "there")
        let before = try contents(of: target)

        #expect(throws: ClaudeThreadCopy.Failure.conflict(file: "\(target)/\(snapshot)")) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)
        }
        #expect(try contents(of: target) == before)

        let otherSource = try home("other-source", agent: "{\"agent\":\"here\"}\n")
        #expect(throws: ClaudeThreadCopy.Failure.conflict(file: "\(target)/\(subagent)")) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: otherSource, to: target)
        }
        #expect(try contents(of: target) == before)
    }

    @Test(.tags(.destructive))
    func refusesToExtendAFileSnapshot() throws {
        let source = try home("source", fileBefore: "before and after")
        let target = try home("target", fileBefore: "before")
        #expect(throws: ClaudeThreadCopy.Failure.conflict(file: "\(target)/\(snapshot)")) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)
        }
        #expect(try read("\(target)/\(snapshot)") == "before")
    }

    @Test(.tags(.destructive))
    func refusesPathsOutsideTheAccount() throws {
        let source = try home("source")
        let target = TestScratch.unique("target")
        let outside = TestScratch.unique("outside")
        let manager = FileManager.default
        try manager.createDirectory(atPath: target, withIntermediateDirectories: true)
        try manager.createDirectory(atPath: outside, withIntermediateDirectories: true)
        try manager.createSymbolicLink(atPath: "\(target)/file-history", withDestinationPath: outside)

        #expect(throws: ClaudeThreadCopy.Failure.unsafePath) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)
        }
        #expect(throws: ClaudeThreadCopy.Failure.unsafePath) {
            try ClaudeThreadCopy.check(sessionID: "../\(thread)", from: source, to: target)
        }
        #expect(!manager.fileExists(atPath: "\(target)/projects"))
        #expect(try contents(of: outside).isEmpty)
    }

    /// A meta that changed more than finishing changes it is another subagent's, and is refused,
    /// as is one that is not a JSON object.
    @Test(.tags(.destructive))
    func refusesASubagentMetaTheSourceDoesNotContinue() throws {
        let source = try home("source")
        try write("{\"agentType\":\"Explore\",\"finished\":true}", to: "\(source)/\(meta)")
        let target = try home("target")
        try write(running, to: "\(target)/\(meta)")
        let before = try contents(of: target)

        #expect(throws: ClaudeThreadCopy.Failure.conflict(file: "\(target)/\(meta)")) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)
        }
        #expect(try contents(of: target) == before)

        let unreadable = try home("unreadable")
        try write("not json", to: "\(unreadable)/\(meta)")
        let unreadableBefore = try contents(of: unreadable)
        #expect(throws: ClaudeThreadCopy.Failure.conflict(file: "\(unreadable)/\(meta)")) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: unreadable)
        }
        #expect(try contents(of: unreadable) == unreadableBefore)
    }

    /// Only a subagent's meta is taken from the source; any other file of that name is refused.
    @Test(.tags(.destructive))
    func refusesAMetaFileOutsideTheSubagents() throws {
        let stray = "projects/\(project)/\(thread)/tool-results/output.meta.json"
        let source = try home("source")
        try write(finished, to: "\(source)/\(stray)")
        let target = try home("target")
        try write(running, to: "\(target)/\(stray)")
        let before = try contents(of: target)

        #expect(throws: ClaudeThreadCopy.Failure.conflict(file: "\(target)/\(stray)")) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)
        }
        #expect(try contents(of: target) == before)
    }

    /// Moving back after a subagent that was cut off by the limit finished on the other account.
    @Test(.tags(.destructive))
    func takesTheSourcesMetaOfASubagentThatFinishedSince() throws {
        let source = try home("source", agent: "{\"agent\":1}\n{\"agent\":2}\n")
        try write(finished, to: "\(source)/\(meta)")
        let target = try home("target")
        try write(running, to: "\(target)/\(meta)")
        let before = try contents(of: target)

        let changes = try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)

        #expect(try read("\(target)/\(meta)") == finished)
        #expect(try read("\(target)/\(subagent)") == "{\"agent\":1}\n{\"agent\":2}\n")
        try changes.undo()
        #expect(try contents(of: target) == before)
    }

    /// Every kind of write happens before the snapshot folder refuses the last file: the transcript
    /// and a subagent extended, a meta rewritten, a subagent and a folder created.
    @Test(.tags(.destructive))
    func takesBackWhatItWroteWhenACopyFailsHalfway() throws {
        let source = try home(
            "source", transcript: "{\"turn\":1}\n{\"turn\":2}\n", agent: "{\"agent\":1}\n{\"agent\":2}\n"
        )
        try write(finished, to: "\(source)/\(meta)")
        try write("{\"agent\":3}\n", to: "\(source)/projects/\(project)/\(thread)/subagents/agent-a2.jsonl")
        try write("result", to: "\(source)/projects/\(project)/\(thread)/tool-results/output.txt")
        try write("later", to: "\(source)/file-history/\(thread)/snapshot@v2")
        let target = try home("target")
        try write(running, to: "\(target)/\(meta)")
        let lockedFolder = "\(target)/file-history/\(thread)"
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedFolder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedFolder) }
        let before = try contents(of: target)

        // The file system's refusal, not ours: a `Failure` would come before the first write.
        #expect(throws: CocoaError.self) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)
        }
        #expect(try contents(of: target) == before)
    }

    /// What the switch does when binding the chat fails after the copy succeeded.
    @Test(.tags(.destructive))
    func undoPutsTheTargetBackAsItWas() throws {
        let source = try home(
            "source", transcript: "{\"turn\":1}\n{\"turn\":2}\n", agent: "{\"agent\":1}\n{\"agent\":2}\n"
        )
        try write("{\"agent\":3}\n", to: "\(source)/projects/\(project)/\(thread)/subagents/agent-a2.jsonl")
        let target = try home("target")
        let before = try contents(of: target)
        let empty = TestScratch.unique("empty")
        try FileManager.default.createDirectory(atPath: empty, withIntermediateDirectories: true)

        try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target).undo()
        try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: empty).undo()

        #expect(try contents(of: target) == before)
        #expect(try contents(of: empty).isEmpty)
    }

    /// What the switch asks before it stops the old process: the same refusal, and no write.
    @Test func checksWithoutWriting() throws {
        let source = try home("source", transcript: "{\"turn\":1}\n{\"turn\":\"here\"}\n")
        let diverged = try home("diverged", transcript: "{\"turn\":1}\n{\"turn\":\"there\"}\n")
        let before = try contents(of: diverged)
        let empty = TestScratch.unique("empty")

        #expect(throws: ClaudeThreadCopy.Failure.conflict(
            file: "\(diverged)/projects/\(project)/\(thread).jsonl"
        )) {
            try ClaudeThreadCopy.check(sessionID: thread, from: source, to: diverged)
        }
        try ClaudeThreadCopy.check(sessionID: thread, from: source, to: empty)

        #expect(try contents(of: diverged) == before)
        #expect(!FileManager.default.fileExists(atPath: empty))
    }

    @Test func doesNothingWhenBothAccountsAreOneDirectory() throws {
        let source = try home("source")
        let alias = TestScratch.unique("alias")
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: source)

        #expect(try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: alias).isEmpty)
    }

    @Test func writesNothingTheTargetAlreadyHas() throws {
        let source = try home("source")
        let target = try home("target")

        #expect(try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target).isEmpty)
    }

    @Test func refusesAThreadTheSourceDoesNotHave() throws {
        let source = TestScratch.unique("empty")
        try FileManager.default.createDirectory(atPath: "\(source)/projects", withIntermediateDirectories: true)

        #expect(throws: ClaudeThreadCopy.Failure.noTranscript(sessionID: thread, home: source)) {
            try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: TestScratch.unique("target"))
        }
    }

    @Test func theDefaultLoginIsTheInheritedConfigDirectory() {
        #expect(ClaudeThreadCopy.home(accountHome: "/profiles/a", environment: ["CLAUDE_CONFIG_DIR": "/x"]) == "/profiles/a")
        #expect(ClaudeThreadCopy.home(accountHome: nil, environment: ["CLAUDE_CONFIG_DIR": "/x"]) == "/x")
        #expect(ClaudeThreadCopy.home(accountHome: nil, environment: [:]).hasSuffix("/.claude"))
    }
}
