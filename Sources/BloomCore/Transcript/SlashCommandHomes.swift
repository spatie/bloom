import Foundation

/// The configuration directories a chat's CLI reads its commands and skills from.
///
/// Nil means the CLI's own default, `~/.claude` or `~/.codex`. Derived from the environment the
/// CLI is launched with rather than restated, so the slash menu and the launch cannot disagree
/// about which directory an agent account points at.
public struct SlashCommandHomes: Hashable, Sendable {
    public var claude: String?
    public var codex: String?

    public init(claude: String? = nil, codex: String? = nil) {
        self.claude = claude
        self.codex = codex
    }

    /// The homes a chat of `kind` launched under `accountHome` would read, nil being no account.
    public init(kind: AgentKind, accountHome: String?, environment: [String: String]) {
        let launched = AgentAccountEnvironment.applying(kind: kind, home: accountHome, to: environment)
        self.init(
            claude: launched["CLAUDE_CONFIG_DIR"].flatMap(Self.nonEmpty),
            codex: launched["CODEX_HOME"].flatMap(Self.nonEmpty)
        )
    }

    private static func nonEmpty(_ path: String) -> String? {
        path.isEmpty ? nil : path
    }
}
