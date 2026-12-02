import Foundation

/// How the sidebar's On hold section is ordered. Workspaces and conversations are one list there,
/// because what is looked for is the thing set aside, whatever kind it is.
public enum OnHoldOrder: String, Sendable, CaseIterable, Identifiable {
    case recent
    case name

    public static let storageKey = "sidebar.onHoldOrder"
    public static let fallback = OnHoldOrder.recent

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .recent: "Most recently held first"
        case .name: "Name"
        }
    }

    public init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? Self.fallback
    }

    /// A hold with no date sorts after every dated one, and ties fall back on the other key, so
    /// the order never depends on where the rows came from.
    public func sorted<Item>(_ items: [Item], name: (Item) -> String, heldAt: (Item) -> Date?) -> [Item] {
        let keyed = items.map { (item: $0, name: name($0), heldAt: heldAt($0) ?? .distantPast) }
        return keyed.sorted { left, right in
            let byName = left.name.localizedStandardCompare(right.name)
            switch self {
            case .recent:
                if left.heldAt != right.heldAt { return left.heldAt > right.heldAt }
                return byName == .orderedAscending
            case .name:
                if byName != .orderedSame { return byName == .orderedAscending }
                return left.heldAt > right.heldAt
            }
        }.map(\.item)
    }
}
