import Foundation

/// The sentence an agent gives when it asks for a workspace to be archived, such as "The pull
/// request is merged and the task is done" or "The owner told me to archive it".
///
/// It exists because an archive an agent asks for happens while nobody is watching: the worktree
/// goes after the turn that asked has ended, and the owner finds a workspace missing from the
/// sidebar with nothing to say why. The reason is what separates "the work is finished" from "it
/// was told to", and only the agent knows which.
///
/// Optional on purpose. A caller that gives none archives exactly as before, because a tool that
/// refused for want of a sentence would leave a finished worktree standing over a formality.
public enum ArchiveReason {
    /// Long enough for a sentence or two, short enough that a transcript note and a notice stay
    /// readable. An agent over it is refused rather than cut, so it rewrites the sentence instead
    /// of having its last words dropped.
    public static let maxLength = 400

    public enum Parsed: Equatable, Sendable {
        case absent
        case given(String)
        case refused(String)
    }

    /// Reads the `reason` argument: nothing, a trimmed sentence, or why it cannot be used.
    ///
    /// Blank counts as nothing rather than as a refusal, because a model that passes an empty
    /// string has told us the same thing as one that left the argument out.
    public static func parse(_ value: JSONValue?) -> Parsed {
        guard let value else { return .absent }
        guard let text = value.stringValue else {
            return .refused("'reason' must be a string. Nothing was archived.")
        }
        let trimmed = collapsed(text)
        guard !trimmed.isEmpty else { return .absent }
        guard trimmed.count <= maxLength else {
            return .refused(
                "'reason' is \(trimmed.count) characters and the limit is \(maxLength). "
                    + "Say it in a sentence or two. Nothing was archived."
            )
        }
        return .given(trimmed)
    }

    /// One line, so a reason holding a newline cannot break the row it is written into.
    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The sentence the transcript note and the notice append, which ends in a full stop whatever
    /// the agent ended its own words with.
    public static func sentence(_ reason: String) -> String {
        let terminators: Set<Character> = [".", "!", "?"]
        let ended = reason.last.map(terminators.contains) ?? false
        return "Reason given by the agent that asked: \(reason)" + (ended ? "" : ".")
    }

    /// What the owner is told at the moment an agent's archive goes through.
    public static func notice(workspace: String, reason: String) -> String {
        "\(workspace) was archived at an agent's request. " + sentence(reason)
    }
}
