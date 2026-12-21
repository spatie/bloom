import Foundation

/// Copies a Claude Code conversation from one account's config directory to another's, so
/// `--resume` finds it under the other login.
///
/// Measured on claude 2.1.333: resuming an id under a `CLAUDE_CONFIG_DIR` that lacks its
/// `projects/<cwd slug>/<id>.jsonl` answers "No conversation found"; once the file is copied the
/// thread resumes under the same id and the new turns are appended to the copy only. The source
/// stays where it was, so moving back is the same copy the other way, and the older file is then
/// a byte prefix of the newer one.
///
/// Nothing the target holds of another version of the thread is lost. A file is written only where
/// the target has none or has a start of the source's, and any other file refuses the whole copy
/// before the first write. This is a refusal and not a backup because a backup of the transcript
/// alone, which is what this once kept, still overwrote the subagent transcripts and file
/// snapshots beside it. The one exception is a subagent's `meta.json`, which the CLI rewrites
/// whole, and there the source's must keep every field of the target's (`isRewrittenWhole`).
/// What was written comes back as `Changes`, so a switch that fails after the copy, at binding the
/// chat, can take it back out.
public enum ClaudeThreadCopy {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case noTranscript(sessionID: String, home: String)
        case unsafePath
        /// The target holds a version of this file that the source does not continue.
        case conflict(file: String)

        public var description: String {
            switch self {
            case .unsafePath:
                "Bloom could not verify that the conversation files belong to the selected accounts."
            case .noTranscript(let sessionID, let home):
                "Claude Code has no conversation \(sessionID) under \(home)"
            case .conflict(let file):
                "That account already holds another version of this conversation, which Bloom will not "
                    + "overwrite: \(file)"
            }
        }
    }

    /// The directory a Claude Code chat runs under: its profile's home, else the
    /// `CLAUDE_CONFIG_DIR` it inherits, else the CLI's own default.
    public static func home(accountHome: String?, environment: [String: String]) -> String {
        SlashCommandHomes(kind: .claudeCode, accountHome: accountHome, environment: environment).claude
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
    }

    /// Empty when both homes resolve to one directory, or the target already had all of it.
    public static func copy(sessionID: String, from source: String, to target: String) throws -> Changes {
        let steps = try plan(sessionID: sessionID, from: source, to: target)
        var changes = Changes()
        do {
            for step in steps {
                try write(step, recordingIn: &changes)
            }
        } catch {
            try? changes.undo()
            throw error
        }
        return changes
    }

    /// Throws what `copy` would refuse with, writing nothing. For asking before the old process is
    /// stopped: a file the target holds that the source does not continue will not start to as
    /// the source grows, so a refusal found here would still be one after the stop.
    public static func check(sessionID: String, from source: String, to target: String) throws {
        _ = try plan(sessionID: sessionID, from: source, to: target)
    }

    /// Every file is judged before the first write, so a refusal leaves the target untouched.
    private static func plan(sessionID: String, from source: String, to target: String) throws -> [Step] {
        guard UUID(uuidString: sessionID) != nil else { throw Failure.unsafePath }
        let sourceHome = URL(fileURLWithPath: source)
        let targetHome = URL(fileURLWithPath: target)
        // A profile's home is often a link to a directory another login also uses. Paths, not URLs:
        // a URL to a real directory ends in a slash and one to a link does not, so they never match.
        guard sourceHome.resolvingSymlinksInPath().path != targetHome.resolvingSymlinksInPath().path else {
            return []
        }
        guard let transcript = try transcript(sessionID: sessionID, in: sourceHome) else {
            throw Failure.noTranscript(sessionID: sessionID, home: source)
        }
        try checkPath(transcript, under: sourceHome)
        let targetProject = targetHome.appendingPathComponent("projects")
            .appendingPathComponent(transcript.deletingLastPathComponent().lastPathComponent)
        let history = sourceHome.appendingPathComponent("file-history").appendingPathComponent(sessionID)
        try checkPath(history, under: sourceHome)
        try checkPath(transcript.deletingPathExtension(), under: sourceHome)
        // Subagent transcripts and large tool results live beside the file, in a folder named
        // after the session; `/rewind` reads file snapshots from `file-history/<id>`.
        let files = [Pair(source: transcript, destination: targetProject.appendingPathComponent(transcript.lastPathComponent))]
            + pairs(in: transcript.deletingPathExtension(), copiedTo: targetProject.appendingPathComponent(sessionID))
            + pairs(
                in: history,
                copiedTo: targetHome.appendingPathComponent("file-history").appendingPathComponent(sessionID)
            )
        return try files.compactMap { pair in
            try checkPath(pair.destination, under: targetHome)
            return try step(for: pair)
        }
    }

    /// The configured home itself may be a link. A link below it could redirect a copy into
    /// another account, even when the final file does not exist yet.
    private static func checkPath(_ file: URL, under home: URL) throws {
        var cursor = file
        while cursor.path != home.path {
            guard cursor.path != "/",
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: cursor.path)) == nil else {
                throw Failure.unsafePath
            }
            cursor = cursor.deletingLastPathComponent()
        }
    }

    /// `--resume` finds a session by id whatever the working directory, so every project folder
    /// is searched. The most recently written copy wins if a thread was carried between folders.
    static func transcript(sessionID: String, in home: URL) throws -> URL? {
        let projects = home.appendingPathComponent("projects")
        guard FileManager.default.fileExists(atPath: projects.path) else { return nil }
        let name = "\(sessionID).jsonl"
        // Listing URLs resolves links in the home (including /var), hiding the path check's root.
        return try FileManager.default.contentsOfDirectory(atPath: projects.path)
            .filter { !$0.hasPrefix(".") }
            .map { projects.appendingPathComponent($0).appendingPathComponent(name) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .max { modified($0) < modified($1) }
    }

    private struct Pair: Equatable {
        let source: URL
        let destination: URL
    }

    private enum Step: Equatable {
        case create(Pair)
        case extend(Pair, originalSize: Int)
        case rewrite(Pair, original: Data)
    }

    /// The CLI writes a subagent's `meta.json` when the subagent starts and replaces it, with
    /// `"finished":true` added inside the braces, when it ends: under `~/.claude/projects`, a
    /// subagent that never ended keeps one without it. So a copy left behind while a subagent ran
    /// is never a start of the finished one, and refusing it would refuse the ordinary move back.
    ///
    /// The source's is taken only when it keeps every field of the target's with the same value,
    /// which is all that finishing does (`keepsEveryField`). Any other difference is refused.
    static func isRewrittenWhole(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        return file.deletingLastPathComponent().lastPathComponent == "subagents"
            && name.hasPrefix("agent-") && name.hasSuffix(".meta.json")
    }

    /// Whether `newer` holds every field of `older` with the same value. A file that is not a
    /// JSON object answers no, so it is refused rather than overwritten.
    static func keepsEveryField(of older: URL, in newer: URL) throws -> Bool {
        guard let before = try JSONSerialization.object(in: older),
              let after = try JSONSerialization.object(in: newer) else { return false }
        return before.allSatisfy { key, value in (after[key] as? NSObject)?.isEqual(value) == true }
    }

    /// Every regular file under `source`, with where it lands under `destination`.
    private static func pairs(in source: URL, copiedTo destination: URL) -> [Pair] {
        guard let files = FileManager.default.enumerator(atPath: source.path) else { return [] }
        var pairs: [Pair] = []
        for case let relative as String in files
        where files.fileAttributes?[.type] as? FileAttributeType == .typeRegular {
            pairs.append(Pair(
                source: source.appendingPathComponent(relative),
                destination: destination.appendingPathComponent(relative)
            ))
        }
        return pairs
    }

    /// Nil when the target already has the file as it is.
    private static func step(for pair: Pair) throws -> Step? {
        guard FileManager.default.fileExists(atPath: pair.destination.path) else { return .create(pair) }
        guard try isPrefix(pair.destination, of: pair.source) else {
            guard isRewrittenWhole(pair.destination),
                  try keepsEveryField(of: pair.destination, in: pair.source) else {
                throw Failure.conflict(file: pair.destination.path)
            }
            return .rewrite(pair, original: try Data(contentsOf: pair.destination))
        }
        let originalSize = try size(of: pair.destination)
        guard try originalSize < size(of: pair.source) else { return nil }
        // Only transcripts grow by appending. A shorter snapshot is a different revision,
        // even when all its bytes happen to match the beginning of the longer one.
        let parent = pair.source.deletingLastPathComponent()
        guard pair.source.pathExtension == "jsonl",
              parent.lastPathComponent == "subagents" || parent.deletingLastPathComponent().lastPathComponent == "projects"
        else { throw Failure.conflict(file: pair.destination.path) }
        return .extend(pair, originalSize: originalSize)
    }

    private static func write(_ step: Step, recordingIn changes: inout Changes) throws {
        switch step {
        case .create(let pair):
            try changes.makeFolder(pair.destination.deletingLastPathComponent())
            try install(pair, expecting: step)
            changes.writes.append(.created(pair.destination))
        case .extend(let pair, let originalSize):
            try install(pair, expecting: step)
            changes.writes.append(.extended(pair.destination, originalSize: originalSize))
        case .rewrite(let pair, let original):
            try install(pair, expecting: step)
            changes.writes.append(.rewritten(pair.destination, original: original))
        }
    }

    /// Through a temporary file in the same folder, so a reader never sees half a transcript.
    private static func install(_ pair: Pair, expecting planned: Step) throws {
        let destination = pair.destination
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString.lowercased())")
        do {
            try FileManager.default.copyItem(at: pair.source, to: staging)
            if case .create = planned {
                try FileManager.default.moveItem(at: staging, to: destination)
            } else {
                // Another CLI can resume the target while Bloom is copying a long transcript.
                guard try step(for: pair) == planned else { throw Failure.conflict(file: destination.path) }
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private static let chunkSize = 1 << 20

    /// Whether `candidate` is the start of `whole`, byte for byte.
    static func isPrefix(_ candidate: URL, of whole: URL) throws -> Bool {
        guard try size(of: candidate) <= size(of: whole) else { return false }
        let shorter = try FileHandle(forReadingFrom: candidate)
        let longer = try FileHandle(forReadingFrom: whole)
        defer {
            try? shorter.close()
            try? longer.close()
        }
        while let chunk = try shorter.read(upToCount: chunkSize), !chunk.isEmpty {
            guard try longer.read(upToCount: chunk.count) == chunk else { return false }
        }
        return true
    }

    private static func size(of file: URL) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
    }

    private static func modified(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}

private extension JSONSerialization {
    /// Nil for a file that is not a JSON object, rather than an error about its syntax.
    static func object(in file: URL) throws -> [String: Any]? {
        let data = try Data(contentsOf: file)
        return (try? jsonObject(with: data)) as? [String: Any]
    }
}
