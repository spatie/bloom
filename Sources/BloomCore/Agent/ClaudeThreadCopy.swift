import Foundation

/// Copies a Claude Code conversation from one account's config directory to another's, so
/// `--resume` finds it under the other login.
///
/// Measured on claude 2.1.333: resuming an id under a `CLAUDE_CONFIG_DIR` that lacks its
/// `projects/<cwd slug>/<id>.jsonl` answers "No conversation found"; once the file is copied the
/// thread resumes under the same id and the new turns are appended to the copy only. The source
/// stays where it was, so moving back is the same copy the other way, and the older file is then
/// a byte prefix of the newer one.
public enum ClaudeThreadCopy {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case noTranscript(sessionID: String, home: String)

        public var description: String {
            switch self {
            case .noTranscript(let sessionID, let home):
                "Claude Code has no conversation \(sessionID) under \(home)"
            }
        }
    }

    public enum Outcome: Equatable, Sendable {
        case copied
        /// Source and target resolve to the same directory, so there was nothing to copy.
        case sameHome
        /// The target held a version of the thread the source does not continue, kept here.
        case copiedKeepingBackup(String)
    }

    /// The directory a Claude Code chat runs under: its profile's home, else the
    /// `CLAUDE_CONFIG_DIR` it inherits, else the CLI's own default.
    public static func home(accountHome: String?, environment: [String: String]) -> String {
        SlashCommandHomes(kind: .claudeCode, accountHome: accountHome, environment: environment).claude
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude").path
    }

    public static func copy(
        sessionID: String, from source: String, to target: String, at now: Date = Date()
    ) throws -> Outcome {
        let sourceHome = URL(fileURLWithPath: source)
        let targetHome = URL(fileURLWithPath: target)
        // A profile's home is often a link to a directory another login also uses. Paths, not URLs:
        // a URL to a real directory ends in a slash and one to a link does not, so they never match.
        guard sourceHome.resolvingSymlinksInPath().path != targetHome.resolvingSymlinksInPath().path else {
            return .sameHome
        }
        guard let transcript = try transcript(sessionID: sessionID, in: sourceHome) else {
            throw Failure.noTranscript(sessionID: sessionID, home: source)
        }
        let projectName = transcript.deletingLastPathComponent().lastPathComponent
        let targetProject = targetHome.appendingPathComponent("projects").appendingPathComponent(projectName)
        try FileManager.default.createDirectory(
            at: targetProject, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )

        let outcome = try copyTranscript(transcript, into: targetProject, at: now)
        // Subagent transcripts and large tool results live beside the file, in a folder named
        // after the session; `/rewind` reads file snapshots from `file-history/<id>`.
        try mergeTree(
            transcript.deletingPathExtension(),
            into: targetProject.appendingPathComponent(sessionID)
        )
        try mergeTree(
            sourceHome.appendingPathComponent("file-history").appendingPathComponent(sessionID),
            into: targetHome.appendingPathComponent("file-history").appendingPathComponent(sessionID)
        )
        return outcome
    }

    /// `--resume` finds a session by id whatever the working directory, so every project folder
    /// is searched. The most recently written copy wins if a thread was carried between folders.
    static func transcript(sessionID: String, in home: URL) throws -> URL? {
        let projects = home.appendingPathComponent("projects")
        guard FileManager.default.fileExists(atPath: projects.path) else { return nil }
        let name = "\(sessionID).jsonl"
        return try FileManager.default.contentsOfDirectory(
            at: projects, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )
        .map { $0.appendingPathComponent(name) }
        .filter { FileManager.default.fileExists(atPath: $0.path) }
        .max { modified($0) < modified($1) }
    }

    private static func copyTranscript(_ transcript: URL, into project: URL, at now: Date) throws -> Outcome {
        let destination = project.appendingPathComponent(transcript.lastPathComponent)
        var outcome = Outcome.copied
        if FileManager.default.fileExists(atPath: destination.path),
           try !isPrefix(destination, of: transcript) {
            let backup = project.appendingPathComponent(
                "\(transcript.lastPathComponent).before-switch-\(Int(now.timeIntervalSince1970))"
            )
            try FileManager.default.moveItem(at: destination, to: backup)
            outcome = .copiedKeepingBackup(backup.path)
        }
        try replace(destination, withCopyOf: transcript)
        // The CLI was told to exit just before this; a line it wrote while the copy ran would
        // otherwise be lost to the new account.
        if try size(of: transcript) != size(of: destination) {
            try replace(destination, withCopyOf: transcript)
        }
        return outcome
    }

    /// Copies every file of `source` over `destination`, keeping files only the destination has.
    private static func mergeTree(_ source: URL, into destination: URL) throws {
        guard let files = FileManager.default.enumerator(atPath: source.path) else { return }
        for case let relative as String in files {
            guard files.fileAttributes?[.type] as? FileAttributeType == .typeRegular else { continue }
            let file = source.appendingPathComponent(relative)
            let copy = destination.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: copy.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try replace(copy, withCopyOf: file)
        }
    }

    /// Through a temporary file in the same folder, so a reader never sees half a transcript.
    private static func replace(_ destination: URL, withCopyOf source: URL) throws {
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString.lowercased())")
        try FileManager.default.copyItem(at: source, to: staging)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
            } else {
                try FileManager.default.moveItem(at: staging, to: destination)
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
