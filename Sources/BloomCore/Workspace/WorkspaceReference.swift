import Foundation

/// A link a workspace's work keeps coming back to: task, merge request, staging, a login pointer.
/// Per workspace, because chats in a worktree come and go. A link and a title, never the linked
/// thing's state. Must never hold a secret, and only the tool descriptions say so.
public struct WorkspaceReference: Identifiable, Sendable, Hashable {
    public var id: WorkspaceReferenceID
    public var workspaceID: WorkspaceID
    public var kind: Kind
    public var title: String
    /// An http or https address, or nil for a reference that is a place rather than a page.
    public var url: String?
    public var detail: String
    public var source: Source
    public var createdAt: Date
    public var updatedAt: Date
    /// Set when the row was removed. Kept so it can be restored; see `maxRemovedPerWorkspace`.
    public var removal: Removal?
    /// The owner's order. New rows go last; ties fall back to kind, then age.
    public var sortOrder: Int

    public init(
        id: WorkspaceReferenceID = .new(),
        workspaceID: WorkspaceID,
        kind: Kind,
        title: String,
        url: String? = nil,
        detail: String = "",
        source: Source,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        removal: Removal? = nil,
        sortOrder: Int = 0
    ) {
        self.id = id
        self.workspaceID = workspaceID
        self.kind = kind
        self.title = title
        self.url = url
        self.detail = detail
        self.source = source
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.removal = removal
        self.sortOrder = sortOrder
    }

    public struct Removal: Sendable, Hashable {
        public var at: Date
        public var by: Source

        public init(at: Date, by: Source) {
            self.at = at
            self.by = by
        }
    }

    /// What a reference is about. Closed, so the band can draw an icon for each and an agent has a
    /// short list to pick from rather than a free text to invent a vocabulary in.
    public enum Kind: String, Sendable, Hashable, CaseIterable {
        case task
        case mergeRequest = "merge_request"
        /// A deployed place to try the work: staging, a preview, the acceptance environment.
        case environment
        case doc
        /// Where a login is, never the secret itself. See the head of this type.
        case credential
        case other

        /// The order the band lists them in, which is the order of the cases.
        var rank: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }

        public var label: String {
            switch self {
            case .task: "Task"
            case .mergeRequest: "Merge request"
            case .environment: "Environment"
            case .doc: "Document"
            case .credential: "Login"
            case .other: "Other"
            }
        }
    }

    /// Who wrote a row, which decides who may change it afterwards.
    public enum Source: String, Sendable, Hashable {
        case agent
        case owner
    }

    // MARK: - Limits

    /// Ceilings against a looping agent, generous for anything a person would keep.
    public static let maxPerWorkspace = 40
    public static let maxTitleLength = 120
    public static let maxDetailLength = 600
    public static let maxAddressLength = 2_048
    /// Removed rows kept for Restore. Older ones are deleted for good.
    public static let maxRemovedPerWorkspace = 20

    // MARK: - Who may change what

    /// An agent may change only what an agent wrote. An owner's edit makes a row the owner's.
    public func mayBeChanged(by caller: Source) -> Bool {
        caller == .owner || source == .agent
    }

    // MARK: - Identity of a link

    /// What makes two writes the same reference: the address with case, fragment and trailing
    /// slash folded, or kind and title when there is no address.
    public static func dedupKey(kind: Kind, title: String, url: String?) -> String {
        if let url, let normalised = normalisedAddress(url) { return "url:" + normalised }
        let folded = title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        return "\(kind.rawValue):" + folded
    }

    static func normalisedAddress(_ address: String) -> String? {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), let host = parts.host?.lowercased()
        else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.fragment = nil
        if parts.path.hasSuffix("/") { parts.path.removeLast() }
        return parts.string
    }

    /// Only the shapes that are the same on every host; the rest is left to the caller.
    public static func inferredKind(from address: String?) -> Kind? {
        guard let address, let parts = URLComponents(string: address) else { return nil }
        let path = parts.path
        if path.contains("/merge_requests/") || path.contains("/pull/") { return .mergeRequest }
        let host = parts.host?.lowercased() ?? ""
        if host.hasSuffix("clickup.com"), path.hasPrefix("/t/") { return .task }
        if path.contains("/browse/") || path.contains("/issues/") || path.contains("/issue/") {
            return .task
        }
        return nil
    }

    // MARK: - Ordering and the unseen marker

    /// The owner's order, then kind, then oldest first, so a row does not move when another is
    /// added.
    public static func ordered(_ references: [WorkspaceReference]) -> [WorkspaceReference] {
        references.sorted {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            if $0.kind.rank != $1.kind.rank { return $0.kind.rank < $1.kind.rank }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
    }

    /// The ids in their new order once `moving` is put just before `target`, or last when the
    /// target is nil. Unchanged when `moving` is not among them.
    public static func reordering(
        _ ids: [WorkspaceReferenceID], moving: WorkspaceReferenceID, before target: WorkspaceReferenceID?
    ) -> [WorkspaceReferenceID] {
        guard ids.contains(moving), moving != target else { return ids }
        var result = ids.filter { $0 != moving }
        let index = target.flatMap { result.firstIndex(of: $0) } ?? result.endIndex
        result.insert(moving, at: index)
        return result
    }

    /// Where one chip sits along the band, for a drag to measure against.
    public struct ChipSpan: Sendable, Hashable {
        public var id: WorkspaceReferenceID
        public var minX: Double
        public var width: Double

        public init(id: WorkspaceReferenceID, minX: Double, width: Double) {
            self.id = id
            self.minX = minX
            self.width = width
        }
    }

    /// The chip a dragged one lands in front of: the first other chip whose middle is right of the
    /// pointer, or nil for last.
    public static func dropTarget(
        pointerX: Double, spans: [ChipSpan], moving: WorkspaceReferenceID
    ) -> WorkspaceReferenceID? {
        spans
            .filter { $0.id != moving }
            .sorted { $0.minX < $1.minX }
            .first { $0.minX + $0.width / 2 > pointerX }?
            .id
    }

    /// How many slots each other chip moves while `moving` is held over the place before `target`:
    /// minus one, nought or one. Read off the order the drop would give, so the gap the
    /// neighbours open is exactly where the chip will land.
    public static func shifts(
        _ ids: [WorkspaceReferenceID], moving: WorkspaceReferenceID, before target: WorkspaceReferenceID?
    ) -> [WorkspaceReferenceID: Int] {
        let landed = reordering(ids, moving: moving, before: target)
        var result: [WorkspaceReferenceID: Int] = [:]
        for (index, id) in ids.enumerated() where id != moving {
            result[id] = (landed.firstIndex(of: id) ?? index) - index
        }
        return result
    }

    /// Whether an agent wrote, changed or removed a row since the list was last opened. Nil is
    /// never. The reader's own changes never count.
    public static func hasUnseen(
        _ references: [WorkspaceReference], removed: [WorkspaceReference] = [], since seen: Date?
    ) -> Bool {
        let changed = references.contains { reference in
            reference.source == .agent && isAfter(reference.updatedAt, seen)
        }
        let removedByAgent = removed.contains { reference in
            guard let removal = reference.removal else { return false }
            return removal.by == .agent && isAfter(removal.at, seen)
        }
        return changed || removedByAgent
    }

    /// Shown while there is a reference, and also while an agent's removal is unseen: otherwise
    /// an agent removing the last one would hide the only way to restore it.
    public static func showsBand(
        _ references: [WorkspaceReference], removed: [WorkspaceReference], since seen: Date?
    ) -> Bool {
        !references.isEmpty || hasUnseen([], removed: removed, since: seen)
    }

    private static func isAfter(_ date: Date, _ seen: Date?) -> Bool {
        guard let seen else { return true }
        return date > seen
    }
}

// MARK: - What a write names

extension WorkspaceReference {
    /// The columns a write names. Nil is "not named", and keeps what the row holds. An empty
    /// `url` or `detail` is named, and clears.
    public struct Change: Sendable, Hashable {
        public var kind: Kind?
        public var title: String?
        public var url: String?
        public var detail: String?

        public init(kind: Kind? = nil, title: String? = nil, url: String? = nil, detail: String? = nil) {
            self.kind = kind
            self.title = title
            self.url = url
            self.detail = detail
        }

        /// The names of the columns this write touches, for an answer that says what landed.
        public var named: [String] {
            var names: [String] = []
            if kind != nil { names.append("kind") }
            if title != nil { names.append("title") }
            if url != nil { names.append("url") }
            if detail != nil { names.append("detail") }
            return names
        }

        /// Trimmed and checked. An address carrying a user name or password is refused: that is
        /// a secret in a column read back to agents.
        public func validated() throws(Problem) -> Change {
            var checked = self
            if let title {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw .blankTitle }
                guard trimmed.count <= WorkspaceReference.maxTitleLength else { throw .titleTooLong }
                checked.title = trimmed
            }
            if let detail {
                let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.count <= WorkspaceReference.maxDetailLength else { throw .detailTooLong }
                checked.detail = trimmed
            }
            if let url {
                checked.url = try Self.checkedAddress(url)
            }
            return checked
        }

        private static func checkedAddress(_ raw: String) throws(Problem) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "" }
            guard trimmed.count <= WorkspaceReference.maxAddressLength else { throw .addressTooLong }
            guard let parts = URLComponents(string: trimmed),
                  let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
                  let host = parts.host, !host.isEmpty
            else { throw .notAWebAddress }
            guard parts.user == nil, parts.password == nil else { throw .addressHasCredentials }
            return trimmed
        }

        /// The row a new reference becomes. Nil when there is no title to give it.
        func inserted(
            into workspaceID: WorkspaceID, by source: Source, at date: Date
        ) -> WorkspaceReference? {
            guard let title else { return nil }
            let address = (url?.isEmpty ?? true) ? nil : url
            return WorkspaceReference(
                workspaceID: workspaceID,
                kind: kind ?? WorkspaceReference.inferredKind(from: address) ?? .other,
                title: title,
                url: address,
                detail: detail ?? "",
                source: source,
                createdAt: date
            )
        }
    }

    /// What is wrong with a write, in terms a form can show and a model can act on.
    public enum Problem: Error, Sendable, Hashable {
        case blankTitle
        case titleTooLong
        case detailTooLong
        case addressTooLong
        case notAWebAddress
        case addressHasCredentials
        case nothingNamed

        public var reason: String {
            switch self {
            case .blankTitle:
                "The title is blank."
            case .titleTooLong:
                "The title is longer than \(WorkspaceReference.maxTitleLength) characters."
            case .detailTooLong:
                "The detail is longer than \(WorkspaceReference.maxDetailLength) characters."
            case .addressTooLong:
                "The address is longer than \(WorkspaceReference.maxAddressLength) characters."
            case .notAWebAddress:
                "The address is not an http or https address."
            case .addressHasCredentials:
                "The address carries a user name or password, which Bloom does not keep."
            case .nothingNamed:
                "Nothing was named to change."
            }
        }
    }

    /// Nil when nothing changes, so an identical write never ticks the update hook.
    func applying(_ change: Change, by caller: Source, at date: Date) -> WorkspaceReference? {
        var next = self
        if let kind = change.kind { next.kind = kind }
        if let title = change.title { next.title = title }
        if let url = change.url { next.url = url.isEmpty ? nil : url }
        if let detail = change.detail { next.detail = detail }
        guard next != self else { return nil }
        next.source = caller
        next.updatedAt = date
        return next
    }

    var dedupKey: String { Self.dedupKey(kind: kind, title: title, url: url) }
}
