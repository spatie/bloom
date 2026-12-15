import Foundation

/// What a person is asked when an agent wants to run a `browser_batch`, and what a yes is good for.
///
/// **A batch needs the permissions of the commands in it, and grants nothing else.** That is how
/// agent-browser's action policy treats one, and the alternative is worse than it looks: the rule
/// the CLI suggests for an MCP tool covers the whole tool, so "Always allow" on a batch of two
/// scrolls would have allowed every click and every fill in every batch after it, in a browser the
/// owner is signed into. So the rules offered are those of the single tools, and a batch made only
/// of tools already allowed for the project is not asked about again.
///
/// What Bloom cannot match is asking about one command and running the others meanwhile. The CLI
/// asks once, before the call, so the answer is for the list.
public enum BrowserBatchPermission {
    /// Whether this is Bloom's own batch. Also under the shorter names an agent other than Claude
    /// Code might report it by, because one that was missed would be remembered as a whole tool.
    static func isBatch(_ toolName: String) -> Bool {
        let name = BrowserPaneToolName.batch
        return [BridgeToolApproval.toolPrefix + name, "\(BridgeRegistration.serverName)__\(name)", name]
            .contains(toolName)
    }

    /// Every command on a line of its own, whole, or nil when this is not a batch Bloom can read.
    static func subject(toolName: String, input: JSONValue) -> String? {
        commands(toolName: toolName, input: input)?.map(\.line).joined(separator: "\n")
    }

    /// The commands in passing, for the row a batch leaves in the transcript and for the record
    /// of a grant, without what was typed into a field.
    static func outline(toolName: String, input: JSONValue) -> String? {
        commands(toolName: toolName, input: input)?.map(\.label).joined(separator: ", ")
    }

    /// The rules that would let this batch through, one for each tool in it that asks. Empty when
    /// a command is not one Bloom knows, since there is no saying what allowing it would allow.
    static func rules(toolName: String, input: JSONValue) -> [PermissionRule] {
        guard let commands = commands(toolName: toolName, input: input) else { return [] }
        let verbs = commands.compactMap(\.verb)
        guard verbs.count == commands.count else { return [] }
        return Set(verbs.map(\.toolName))
            .subtracting(BridgeToolApproval.selfApproved)
            .sorted()
            .map { PermissionRule(toolName: BridgeToolApproval.toolPrefix + $0) }
    }

    /// The same rules in place of the one the agent suggested. Kept and matched by Bloom and never
    /// sent back: the agent is told yes to this one call, because all it could remember is a rule
    /// for the whole tool or one Bloom made up.
    static func suggestion(for ask: PermissionAsk) -> PermissionSuggestion? {
        let rules = rules(toolName: ask.toolName, input: ask.input)
        guard !rules.isEmpty else { return nil }
        return PermissionSuggestion(type: "addRules", behavior: "allow", rules: rules)
    }

    private static func commands(toolName: String, input: JSONValue) -> [BrowserBatchCommand]? {
        guard isBatch(toolName) else { return nil }
        return try? BrowserBatchCommand.list(input["commands"]).get()
    }
}
