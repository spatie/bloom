import Testing
import Foundation
@testable import BloomCore

private let thread = "f34389ab-a88c-4d36-8ef2-b19ee8dc0d8d"
private let project = "-Users-me-work-tree"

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
private func home(_ name: String, transcript: String = "{\"turn\":1}\n") throws -> String {
    let home = TestScratch.unique(name)
    try write(transcript, to: "\(home)/projects/\(project)/\(thread).jsonl")
    try write("{\"agent\":1}\n", to: "\(home)/projects/\(project)/\(thread)/subagents/agent-a1.jsonl")
    try write("before", to: "\(home)/file-history/\(thread)/snapshot@v1")
    return home
}

@Suite("Copying a Claude Code thread to another account", .scratchDirectory)
struct ClaudeThreadCopyTests {
    @Test func copiesTheTranscriptItsFolderAndItsFileHistory() throws {
        let source = try home("source")
        let target = TestScratch.unique("target")

        let outcome = try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)

        #expect(outcome == .copied)
        #expect(try read("\(target)/projects/\(project)/\(thread).jsonl") == "{\"turn\":1}\n")
        #expect(try read("\(target)/projects/\(project)/\(thread)/subagents/agent-a1.jsonl") == "{\"agent\":1}\n")
        #expect(try read("\(target)/file-history/\(thread)/snapshot@v1") == "before")
        #expect(try read("\(source)/projects/\(project)/\(thread).jsonl") == "{\"turn\":1}\n")
    }

    /// Moving back: the account left behind holds the start of what the other one went on to write.
    @Test func overwritesAnOlderCopyWithoutABackup() throws {
        let source = try home("source", transcript: "{\"turn\":1}\n{\"turn\":2}\n")
        let target = try home("target", transcript: "{\"turn\":1}\n")

        let outcome = try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target)

        #expect(outcome == .copied)
        #expect(try read("\(target)/projects/\(project)/\(thread).jsonl") == "{\"turn\":1}\n{\"turn\":2}\n")
    }

    @Test(.tags(.destructive))
    func keepsADivergedCopyAside() throws {
        let source = try home("source", transcript: "{\"turn\":1}\n{\"turn\":\"here\"}\n")
        let target = try home("target", transcript: "{\"turn\":1}\n{\"turn\":\"there\"}\n")
        let moment = Date(timeIntervalSince1970: 1_789_760_000)

        let outcome = try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: target, at: moment)

        let backup = "\(target)/projects/\(project)/\(thread).jsonl.before-switch-1789760000"
        #expect(outcome == .copiedKeepingBackup(backup))
        #expect(try read(backup) == "{\"turn\":1}\n{\"turn\":\"there\"}\n")
        #expect(try read("\(target)/projects/\(project)/\(thread).jsonl") == "{\"turn\":1}\n{\"turn\":\"here\"}\n")
    }

    @Test func doesNothingWhenBothAccountsAreOneDirectory() throws {
        let source = try home("source")
        let alias = TestScratch.unique("alias")
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: source)

        #expect(try ClaudeThreadCopy.copy(sessionID: thread, from: source, to: alias) == .sameHome)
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
