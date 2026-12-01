import Foundation

/// Every request Chrome made since the bridge connected, indexed by tab and by
/// window so a group column can show its member's full history, including
/// traffic from before the tab was added to the group.
@MainActor
final class TrafficStore {
    static let backgroundTabID = -1

    private var byTab: [Int: RequestList] = [:]
    private var byWindow: [Int: RequestList] = [:]
    /// Chrome requestId -> the entry currently receiving its events.
    private var inFlight: [String: NetRequest] = [:]
    private var hops: [String: Int] = [:]

    private(set) var totalCount = 0

    func list(forTab tabId: Int) -> RequestList {
        if let list = byTab[tabId] { return list }
        let list = RequestList()
        byTab[tabId] = list
        return list
    }

    func list(forWindow windowId: Int) -> RequestList {
        if let list = byWindow[windowId] { return list }
        let list = RequestList()
        byWindow[windowId] = list
        return list
    }

    func count(forTab tabId: Int) -> Int {
        byTab[tabId]?.items.count ?? 0
    }

    /// Applies a batch of webRequest events. `windowForTab` resolves a window
    /// when the extension couldn't attach one; `accept` can reject new requests.
    func apply(_ events: [WireNetEvent], windowForTab: (Int) -> Int?, accept: ((WireNetEvent) -> Bool)? = nil) {
        for event in events {
            switch event.k {
            case "req":
                if let accept, !accept(event) { continue }
                let hop = (hops[event.id] ?? 0) + 1
                hops[event.id] = hop
                let tabId = event.tab ?? Self.backgroundTabID
                let windowId = tabId >= 0 ? (event.win ?? windowForTab(tabId)) : nil
                let request = NetRequest(id: "\(event.id)#\(hop)", event: event, windowId: windowId)
                inFlight[event.id] = request
                list(forTab: tabId).append(request)
                if let windowId { list(forWindow: windowId).append(request) }
                totalCount += 1

            case "sent":
                inFlight[event.id]?.requestHeaders = event.headers ?? []

            case "headers":
                guard let request = inFlight[event.id] else { continue }
                request.statusCode = event.status
                request.statusLine = event.statusLine
                request.responseHeaders = event.headers ?? []

            case "response":
                guard let request = inFlight[event.id] else { continue }
                request.responseStartTime = event.t
                request.statusCode = event.status ?? request.statusCode
                request.remoteIP = event.ip ?? request.remoteIP
                request.fromCache = event.fromCache ?? false

            case "redirect":
                guard let request = inFlight[event.id] else { continue }
                request.statusCode = event.status
                request.statusLine = event.statusLine ?? request.statusLine
                request.remoteIP = event.ip ?? request.remoteIP
                request.fromCache = event.fromCache ?? false
                if let headers = event.headers, !headers.isEmpty { request.responseHeaders = headers }
                request.redirectURL = event.redirectUrl
                request.endTime = event.t
                request.state = .redirected

            case "done":
                guard let request = inFlight.removeValue(forKey: event.id) else { continue }
                hops[event.id] = nil
                request.statusCode = event.status ?? request.statusCode
                request.remoteIP = event.ip ?? request.remoteIP
                request.fromCache = event.fromCache ?? request.fromCache
                request.endTime = event.t
                request.state = .finished

            case "error":
                guard let request = inFlight.removeValue(forKey: event.id) else { continue }
                hops[event.id] = nil
                request.error = event.error
                request.endTime = event.t
                request.state = .failed

            default:
                break
            }
        }
    }

    func clear(tabs: [Int], windows: [Int]) {
        for id in tabs { byTab[id]?.removeAll() }
        for id in windows { byWindow[id]?.removeAll() }
    }

    /// Frees history nobody can see any more (closed and not in a group).
    func discard(tabs: Set<Int>, windows: Set<Int>) {
        for id in tabs { byTab[id] = nil }
        for id in windows { byWindow[id] = nil }
    }

    func hasList(forTab tabId: Int) -> Bool { byTab[tabId] != nil }
}
