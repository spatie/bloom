import Foundation

/// The Mistral Vibe rows of the Agents settings screen.
///
/// Kept beside the backend rather than in `AgentCatalog.swift`, so the shared file carries one
/// `case` for Mistral and nothing else to conflict on.
///
/// **Two sources, because no file says who is signed in.** The browser sign-in's tokens are in
/// the keychain, so the account's email is not in any file Bloom can read, and Bloom does not open
/// the keychain. What is readable and not secret is `auth_mechanism.json`, which records whether
/// the user chose the browser sign-in or an API key, and the existence of sealed tokens or of a
/// key's name in `.env`; the key's value is never read into anything that is kept. That decides
/// whether Vibe is signed in at all. Who, on which plan and how much of its allowance is used is
/// then Vibe's own answer, asked over ACP. See `MistralAccount`.
extension AgentCatalog {
    static var mistralHome: String { "\(NSHomeDirectory())/.vibe" }

    /// What a Vibe home says about how it is signed in.
    public struct MistralAuth: Sendable, Hashable {
        /// `oidc` or `api_key`, from `auth_mechanism.json`.
        public var mechanism: String?
        public var hasBrowserSignIn: Bool
        public var hasStoredAPIKey: Bool

        public init(mechanism: String? = nil, hasBrowserSignIn: Bool = false, hasStoredAPIKey: Bool = false) {
            self.mechanism = mechanism
            self.hasBrowserSignIn = hasBrowserSignIn
            self.hasStoredAPIKey = hasStoredAPIKey
        }

        public var isEmpty: Bool { mechanism == nil && !hasBrowserSignIn && !hasStoredAPIKey }
    }

    static func readMistralAuth(home: String = mistralHome) -> MistralAuth {
        let manager = FileManager.default
        let mechanism = manager.contents(atPath: "\(home)/auth_mechanism.json").flatMap(decodeMistralMechanism)
        let sealed = manager.fileExists(atPath: "\(home)/oidc_tokens.sealed.json")
            || manager.fileExists(atPath: "\(home)/oidc_tokens.json")
        let env = manager.contents(atPath: "\(home)/.env").map(envNamesAPIKey) ?? false
        return MistralAuth(mechanism: mechanism, hasBrowserSignIn: sealed, hasStoredAPIKey: env)
    }

    public static func decodeMistralMechanism(_ data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let mechanism = root["mechanism"] as? String, !mechanism.isEmpty else { return nil }
        return mechanism
    }

    /// Whether `.env` assigns a non-empty `MISTRAL_API_KEY`. Only the name is matched and only a
    /// yes or no leaves this function; the value is never copied out of the line it is on.
    public static func envNamesAPIKey(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        return text.split(whereSeparator: \.isNewline).contains { line in
            var body = line.trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("export ") { body = String(body.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard let equals = body.firstIndex(of: "=") else { return false }
            let name = body[..<equals].trimmingCharacters(in: .whitespaces)
            let value = body[body.index(after: equals)...]
                .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            return name == "MISTRAL_API_KEY" && !value.isEmpty
        }
    }

    /// The account table for Vibe, or empty when nothing says it is signed in, which Settings
    /// and the welcome window read as "needs sign-in".
    /// Reads the files, and asks Vibe for the account only when they say it is signed in: a
    /// signed out Vibe would only refuse the session.
    static func readMistralDetails(executablePath: String, version: String?) async -> [AgentDetail] {
        let auth = readMistralAuth()
        let key = ProcessInfo.processInfo.environment["MISTRAL_API_KEY"]
        let apiKeyIsSet = !(key ?? "").isEmpty
        guard !auth.isEmpty || apiKeyIsSet else { return [] }
        let account = await MistralAccount.read(executable: executablePath)
        return mistralDetails(auth: auth, version: version, apiKeyIsSet: apiKeyIsSet, account: account)
    }

    public static func mistralDetails(
        auth: MistralAuth, version: String?, apiKeyIsSet: Bool, account: MistralAccount? = nil
    ) -> [AgentDetail] {
        guard !auth.isEmpty || apiKeyIsSet else { return [] }
        var details = [
            AgentDetail(label: "Version", value: version ?? unknown),
            AgentDetail(label: "Provider", value: "Mistral AI"),
            AgentDetail(label: "Login method", value: mistralLoginMethod(auth: auth, apiKeyIsSet: apiKeyIsSet)),
            AgentDetail(label: "Account", value: account?.email ?? account?.name ?? unknown),
        ]
        if let organisation = account?.organisation {
            details.append(AgentDetail(label: "Organisation", value: organisation))
        }
        if let plan = account?.plan { details.append(AgentDetail(label: "Plan", value: plan)) }
        if let allowance = account?.allowanceSentence() {
            details.append(AgentDetail(label: "Allowance", value: allowance))
        }
        return details
    }

    static func mistralLoginMethod(auth: MistralAuth, apiKeyIsSet: Bool) -> String {
        if apiKeyIsSet { return "API key (MISTRAL_API_KEY set)" }
        switch auth.mechanism {
        case "oidc": return "Mistral sign-in"
        case "api_key": return auth.hasStoredAPIKey ? "API key (in ~/.vibe/.env)" : "API key"
        default:
            if auth.hasBrowserSignIn { return "Mistral sign-in" }
            if auth.hasStoredAPIKey { return "API key (in ~/.vibe/.env)" }
            return unknown
        }
    }
}
