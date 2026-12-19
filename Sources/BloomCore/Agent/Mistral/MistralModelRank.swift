import Foundation

/// The order Vibe's models are offered in, and which ids are Mistral's.
///
/// The catalog's own order is kept, with the account's default first. Grok's ranking parses a
/// version out of every id, and Mistral's ids do not share one shape to parse: an alias such as
/// `mistral-large-4-0` writes its version with dashes, `devstral-small` has none, and the catalog
/// is curated by Mistral for this one surface (`surface=vibe-code`), so its order is already a
/// decision somebody took. Sorting it by a guessed version would replace that decision with a
/// worse one.
public enum MistralModelRank {
    public static func ordered(_ models: [MistralModel]) -> [MistralModel] {
        models.filter(\.isDefault) + models.filter { !$0.isDefault }
    }

    /// Whether this id is one of Mistral's, so a stored `mistral-large-4-0` opens Vibe without a
    /// fetch.
    ///
    /// The families are Mistral's own names, every one of which is a word Mistral coined for a
    /// model line. Nothing Claude Code, Codex or Grok ships starts with any of them, which is the
    /// same argument `GrokModelRank.recognises` makes for `grok-`.
    public static func recognises(_ raw: String) -> Bool {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return families.contains { id == $0 || id.hasPrefix("\($0)-") }
    }

    private static let families = ["mistral", "devstral", "magistral", "codestral", "ministral"]
}
