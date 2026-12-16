import Foundation

/// Taking the images out of archived transcripts, which is most of what a large database holds.
///
/// Measured on the owner's 5.4 GB database: 3,512 tool results carrying a screenshot or an image
/// file an agent read held 1.8 GB, under half a percent of the messages for forty percent of the
/// bytes. Claude Code stores each one twice, once as the API's `source.data` and once as its own
/// `tool_use_result.file.base64`.
///
/// Bloom never draws these. `AgentEvent.renderToolResultContent` only notes that a result had an
/// image, so stripping the base64 leaves every transcript reading exactly as it did, provided the
/// `"type": "image"` block itself stays.
public enum ArchivedImageCleanup {
    /// The ages offered, in days since the workspace was archived.
    public static let dayChoices = [7, 14, 30, 90]

    /// A payload smaller than this is not looked into. It lets the store skip reading most of the
    /// table through `messages_session_size`, and what it leaves behind measured 42 images under
    /// one megabyte together.
    public static let minimumPayloadBytes = 16 * 1024

    private static let secondsPerDay: TimeInterval = 24 * 60 * 60

    /// One choice in the menu, with what taking it would give back.
    public struct Option: Sendable, Hashable, Identifiable {
        public let days: Int
        public let bytes: Int

        public init(days: Int, bytes: Int) {
            self.days = days
            self.bytes = bytes
        }

        public var id: Int { days }

        /// Workspaces archived before this moment are the ones the option covers.
        public func cutoff(now: Date) -> Date {
            now.addingTimeInterval(-Double(days) * ArchivedImageCleanup.secondsPerDay)
        }

        /// The size is in the label because it is what the choice is made on.
        public var menuLabel: String {
            "Archived over \(days) days ago (\(ArchiveDeletion.bytes(bytes)))"
        }

        public var confirmationTitle: String {
            "Remove images from workspaces archived over \(days) days ago?"
        }

        public var confirmationMessage: String {
            "About \(ArchiveDeletion.bytes(bytes)) of screenshots and image files that agents read "
                + "will be removed from these transcripts. The transcripts still read the same, "
                + "because Bloom never showed these images. The database is compacted afterwards, "
                + "which can take a minute. This cannot be undone."
        }
    }

    /// The images one archived workspace still holds.
    public struct Weight: Sendable, Hashable {
        public let workspaceID: WorkspaceID
        public let archivedAt: Date
        public let bytes: Int

        public init(workspaceID: WorkspaceID, archivedAt: Date, bytes: Int) {
            self.workspaceID = workspaceID
            self.archivedAt = archivedAt
            self.bytes = bytes
        }
    }

    /// Every choice in `dayChoices`, each with the bytes it would cover, nothing dropped: a choice
    /// worth nothing is still shown, so the menu reads the same from one day to the next.
    public static func options(_ weights: [Weight], now: Date) -> [Option] {
        dayChoices.map { days in
            let cutoff = Option(days: days, bytes: 0).cutoff(now: now)
            let bytes = weights.filter { $0.archivedAt <= cutoff }.reduce(0) { $0 + $1.bytes }
            return Option(days: days, bytes: bytes)
        }
    }

    /// The payload with every image's base64 taken out, or nil when there was none to take.
    ///
    /// The image block stays, with `source.type` set to `removed`, so the transcript still says
    /// that the tool returned an image, and a later reader can tell it was removed on purpose.
    public static func stripped(_ payload: JSONValue) -> JSONValue? {
        var changed = false
        let result = strip(payload, changed: &changed)
        return changed ? result : nil
    }

    private static func strip(_ value: JSONValue, changed: inout Bool) -> JSONValue {
        switch value {
        case .array(let items):
            return .array(items.map { strip($0, changed: &changed) })
        case .object(var object):
            if object["type"]?.stringValue == "image" {
                stripImage(&object, changed: &changed)
            }
            for (key, child) in object {
                object[key] = strip(child, changed: &changed)
            }
            return .object(object)
        default:
            return value
        }
    }

    /// The two places Claude Code puts the bytes: the API's `source.data`, and the
    /// `file.base64` of its own `tool_use_result`.
    private static func stripImage(_ image: inout [String: JSONValue], changed: inout Bool) {
        if case .object(var source) = image["source"], source["data"] != nil {
            source["data"] = nil
            source["type"] = .string("removed")
            image["source"] = .object(source)
            changed = true
        }
        if case .object(var file) = image["file"], file["base64"] != nil {
            file["base64"] = nil
            image["file"] = .object(file)
            changed = true
        }
    }
}
