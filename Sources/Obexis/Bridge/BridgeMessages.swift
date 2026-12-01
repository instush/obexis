import Foundation

// Wire format shared with ChromeExtension/background.js.

struct HTTPHeader: Codable, Hashable, Sendable {
    var name: String
    var value: String?
}

struct WireTab: Codable, Hashable, Sendable {
    var id: Int
    var windowId: Int
    var index: Int
    var title: String
    var url: String
    var favIconUrl: String?
    var active: Bool
    var openerTabId: Int?
    var status: String?
    var incognito: Bool
    var audible: Bool
}

struct WireWindow: Codable, Hashable, Sendable {
    var id: Int
    var type: String
    var focused: Bool
    var incognito: Bool
    var state: String?
    var tabs: [WireTab]
}

struct WireBody: Codable, Hashable, Sendable {
    var error: String?
    var form: [String: [String]]?
    var text: String?
    var base64: String?
    var size: Int?
    var truncated: Bool?
}

/// One webRequest lifecycle event. `k` says which:
/// req, sent, headers, response, redirect, done, error.
struct WireNetEvent: Codable, Sendable {
    var k: String
    var id: String
    var t: Double
    var tab: Int?
    var win: Int?
    var frame: Int?
    var parentFrame: Int?
    var type: String?
    var method: String?
    var url: String?
    var initiator: String?
    var body: WireBody?
    var headers: [HTTPHeader]?
    var status: Int?
    var statusLine: String?
    var ip: String?
    var fromCache: Bool?
    var redirectUrl: String?
    var error: String?
    /// False when captured with Full Details off (no headers or body).
    var full: Bool?
}

struct WireHello: Codable, Sendable {
    var version: Int
    var extensionId: String?
    var extensionVersion: String?
    /// The build stamp (manifest version_name) the extension is running.
    var extensionBuild: String?
    var userAgent: String?
}

enum IncomingMessage: Sendable {
    case hello(WireHello)
    case snapshot([WireWindow])
    case net([WireNetEvent])
    case ping

    private struct Envelope: Decodable { var type: String }
    private struct SnapshotPayload: Decodable { var windows: [WireWindow] }
    private struct NetPayload: Decodable { var events: [WireNetEvent] }

    static func decode(_ data: Data) -> IncomingMessage? {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(Envelope.self, from: data) else { return nil }
        switch envelope.type {
        case "hello": return (try? decoder.decode(WireHello.self, from: data)).map(IncomingMessage.hello)
        case "snapshot": return (try? decoder.decode(SnapshotPayload.self, from: data)).map { .snapshot($0.windows) }
        case "net": return (try? decoder.decode(NetPayload.self, from: data)).map { .net($0.events) }
        case "ping": return .ping
        default: return nil
        }
    }
}

/// Which tabs the extension should watch, and how much detail to capture.
/// Everything else is never observed.
struct WatchConfig: Equatable, Sendable {
    var tabs: Set<Int> = []
    var windows: Set<Int> = []
    var background = false
    /// Tabs/popups opened from these are watched from their first request.
    var followTabs: Set<Int> = []
    var followWindows: Set<Int> = []
    /// Tabs the user removed from a following group.
    var ignore: Set<Int> = []
    var full = true

    var isEmpty: Bool { tabs.isEmpty && windows.isEmpty && !background }
}

enum OutgoingCommand: Sendable {
    case configure(WatchConfig)
    case requestSnapshot
    case focusTab(Int)
    case focusWindow(Int)
    case reloadTab(Int)

    var json: Data {
        let object: [String: Any]
        switch self {
        case .configure(let c):
            object = [
                "type": "configure",
                "tabs": c.tabs.sorted(),
                "windows": c.windows.sorted(),
                "background": c.background,
                "followTabs": c.followTabs.sorted(),
                "followWindows": c.followWindows.sorted(),
                "ignore": c.ignore.sorted(),
                "full": c.full,
            ]
        case .requestSnapshot: object = ["type": "requestSnapshot"]
        case .focusTab(let id): object = ["type": "focusTab", "tabId": id]
        case .focusWindow(let id): object = ["type": "focusWindow", "windowId": id]
        case .reloadTab(let id): object = ["type": "reloadTab", "tabId": id]
        }
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}
