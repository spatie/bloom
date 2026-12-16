import Foundation

/// Why a `reference_*` tool would not act: the argument, whether a retry helps, what would work.
public enum WorkspaceReferenceTrouble: Error, Sendable, Equatable {
    /// The write failed `WorkspaceReference.Change.validated()`.
    case invalid(WorkspaceReference.Problem)
    case noTitle
    case noID(tool: String)
    case unknownKind(given: String)
    case notInAWorkspace(tool: String, doing: String)
    /// No reference with that id in this workspace. Carries what there is.
    case unknownID(given: String, known: [String])
    /// An agent tried to change or remove a row the owner wrote.
    case ownersEntry(title: String, tool: String)
    case collides(title: String, id: String)
    case full
    case unexplained(String)

    public var sentence: String {
        switch self {
        case .invalid(let problem):
            return """
                \(problem.reason) Nothing was saved. Retrying the same call will fail the same \
                way, so change that argument first.
                """

        case .noTitle:
            return """
                reference_add needs a 'title', and it cannot be blank: it is the only thing the \
                owner reads in the list. Say what the link is, for example 'Task: export invoices \
                to PDF' or 'Staging'.
                """

        case .noID(let tool):
            return """
                \(tool) needs the 'id' of the reference. reference_list prints it; it is not \
                something to guess.
                """

        case .unknownKind(let given):
            let names = WorkspaceReference.Kind.allCases.map(\.rawValue).joined(separator: ", ")
            return """
                '\(given)' is not a kind of reference. The kinds are \(names). Leave 'kind' out to \
                have Bloom work it out from the address, and fall back to 'other'.
                """

        case let .notInAWorkspace(tool, doing):
            return BridgeWorkspaceScope.refusal(tool: tool, doing: doing)

        case let .unknownID(given, known):
            guard !known.isEmpty else {
                return """
                    This workspace has no saved references, so there is no '\(given)' to act on. \
                    Retrying will not change that. reference_add saves one.
                    """
            }
            return """
                This workspace has no reference with the id '\(given)'. Its references have the \
                ids \(known.joined(separator: ", ")). Retrying with the same id will fail the same \
                way; call reference_list to see them with their titles.
                """

        case let .ownersEntry(title, tool):
            return """
                '\(title)' was written by the owner, so \(tool) will not touch it: they have the \
                last word on what they put there. Leave it as it is. If it is wrong, tell the \
                owner what it should say.
                """

        case let .collides(title, id):
            return """
                That would make this reference the same link as '\(title)' (id \(id)), which this \
                workspace already holds. Nothing was changed. Update or remove that one instead, \
                or give this one a different address.
                """

        case .full:
            return """
                This workspace already holds \(WorkspaceReference.maxPerWorkspace) references, \
                which is as many as it keeps. Nothing was saved. Remove one that is out of date \
                with reference_remove, or update one with reference_update.
                """

        case .unexplained(let message):
            return "Bloom could not do that: \(message)"
        }
    }
}
