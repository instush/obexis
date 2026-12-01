import Foundation

/// Something that can be a column in a group.
enum MemberRef: Hashable, Codable, Sendable {
    /// A single tab (a popup's only tab counts too).
    case tab(Int)
    /// Every tab in a Chrome window, including ones opened later.
    case window(Int)
    /// Requests with no tab: service workers, extensions, prefetch.
    case background
}

struct GroupMember: Identifiable, Hashable, Codable, Sendable {
    var ref: MemberRef
    /// Last-known details, kept so a closed tab's column still has a header.
    var title: String
    var url: String
    var favIconUrl: String?
    var windowType: String?

    var id: MemberRef { ref }
}

struct TrafficGroup: Identifiable, Hashable, Codable, Sendable {
    var id = UUID()
    var name: String
    var members: [GroupMember] = []
    /// Add tabs and popups opened from a member automatically.
    var followOpenedTabs = true
    /// Tabs the user removed, so following doesn't add them back.
    var dismissedTabs: Set<Int> = []
    var columnWidth: Double = 280
    /// This group's own request filter; every group keeps its own.
    var filterText = ""
    var resourceFilter: ResourceKind = .all

    var hasActiveFilter: Bool {
        !filterText.trimmingCharacters(in: .whitespaces).isEmpty || resourceFilter != .all
    }

    init(name: String) {
        self.name = name
    }

    /// Fields added in later versions fall back to defaults, so older
    /// groups.json files keep loading.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        members = (try? c.decodeIfPresent([GroupMember].self, forKey: .members)) ?? []
        followOpenedTabs = (try? c.decodeIfPresent(Bool.self, forKey: .followOpenedTabs)) ?? true
        dismissedTabs = (try? c.decodeIfPresent(Set<Int>.self, forKey: .dismissedTabs)) ?? []
        columnWidth = (try? c.decodeIfPresent(Double.self, forKey: .columnWidth)) ?? 280
        filterText = (try? c.decodeIfPresent(String.self, forKey: .filterText)) ?? ""
        resourceFilter = (try? c.decodeIfPresent(ResourceKind.self, forKey: .resourceFilter)) ?? .all
    }

    func contains(_ ref: MemberRef) -> Bool {
        members.contains { $0.ref == ref }
    }
}
