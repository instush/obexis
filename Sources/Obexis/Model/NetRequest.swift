import Foundation
import Observation

/// One HTTP request as Chrome DevTools would list it. A redirect chain shares
/// a Chrome `requestId` but becomes one entry per hop, like the Network panel.
@Observable
final class NetRequest: Identifiable {
    enum State { case pending, finished, redirected, failed }

    let id: String
    let requestId: String
    let tabId: Int
    let windowId: Int?
    let frameId: Int
    let parentFrameId: Int
    let type: String
    let method: String
    let url: String
    let initiator: String?
    let startTime: Double
    let requestBody: WireBody?
    /// What DevTools shows in the "Name" column.
    let name: String
    /// Captured with Full Details on: request/response headers and body.
    let hasDetails: Bool

    var state: State = .pending
    var statusCode: Int?
    var statusLine: String?
    var remoteIP: String?
    var fromCache = false
    var requestHeaders: [HTTPHeader] = []
    var responseHeaders: [HTTPHeader] = []
    var responseStartTime: Double?
    var endTime: Double?
    var redirectURL: String?
    var error: String?

    init(id: String, event: WireNetEvent, windowId: Int?) {
        self.id = id
        self.requestId = event.id
        self.tabId = event.tab ?? -1
        self.windowId = windowId
        self.frameId = event.frame ?? 0
        self.parentFrameId = event.parentFrame ?? -1
        self.type = event.type ?? "other"
        self.method = event.method ?? "GET"
        self.url = event.url ?? ""
        self.initiator = event.initiator
        self.startTime = event.t
        self.requestBody = event.body
        self.name = RequestName.make(from: event.url ?? "")
        self.hasDetails = event.full ?? true
    }

    var isDocument: Bool { type == "main_frame" }

    var isError: Bool {
        state == .failed || (statusCode ?? 0) >= 400
    }

    var host: String { URLComponents(string: url)?.host ?? "" }

    var duration: Double? { endTime.map { $0 - startTime } }

    var resourceKind: ResourceKind { ResourceKind(webRequestType: type) }

    func matches(_ query: String) -> Bool {
        query.isEmpty
            || url.localizedCaseInsensitiveContains(query)
            || method.localizedCaseInsensitiveContains(query)
            || statusCode.map { String($0).hasPrefix(query) } == true
    }
}

/// The resource-type filter buttons from Chrome's Network panel.
enum ResourceKind: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case all = "All"
    case fetch = "Fetch/XHR"
    case doc = "Doc"
    case css = "CSS"
    case js = "JS"
    case font = "Font"
    case img = "Img"
    case media = "Media"
    case ws = "WS"
    case other = "Other"

    var id: String { rawValue }

    init(webRequestType type: String) {
        switch type {
        case "xmlhttprequest": self = .fetch
        case "main_frame", "sub_frame": self = .doc
        case "stylesheet": self = .css
        case "script": self = .js
        case "font": self = .font
        case "image", "imageset": self = .img
        case "media": self = .media
        case "websocket": self = .ws
        default: self = .other
        }
    }
}

/// An append-only, capped list of requests. Views observe `items`.
@Observable
final class RequestList {
    static let cap = 20_000

    private(set) var items: [NetRequest] = []
    /// Bumped whenever items are removed, so incremental readers start over.
    private(set) var resets = 0

    func append(_ request: NetRequest) {
        items.append(request)
        if items.count > Self.cap + 2_000 {
            items.removeFirst(items.count - Self.cap)
            resets += 1
        }
    }

    func removeAll() {
        items.removeAll()
        resets += 1
    }
}

enum RequestName {
    /// Mirrors how DevTools names a request: the last path component plus the
    /// query string, falling back to the host for "/".
    static func make(from urlString: String) -> String {
        if urlString.hasPrefix("data:") {
            return urlString.count > 64 ? String(urlString.prefix(64)) + "…" : urlString
        }
        if urlString.hasPrefix("blob:") || urlString.hasPrefix("about:") {
            return urlString
        }
        guard let components = URLComponents(string: urlString) else { return urlString }

        let path = components.percentEncodedPath
        let hasTrailingSlash = path.count > 1 && path.hasSuffix("/")
        let trimmed = hasTrailingSlash ? String(path.dropLast()) : path
        let last = trimmed.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""

        var name: String
        if last.isEmpty {
            name = components.host ?? urlString
        } else {
            name = (last.removingPercentEncoding ?? last) + (hasTrailingSlash ? "/" : "")
        }
        if let query = components.percentEncodedQuery, !query.isEmpty {
            name += "?" + query
        }
        return name
    }
}
