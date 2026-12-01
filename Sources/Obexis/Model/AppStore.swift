import AppKit
import Foundation
import Observation

enum SidebarItem: Hashable {
    case allTabs
    case group(UUID)
}

@MainActor
@Observable
final class AppStore {
    enum BridgeStatus: Equatable {
        case starting
        case listening
        case failed(String)
    }

    // Bridge
    private(set) var bridgeStatus: BridgeStatus = .starting
    private(set) var clients: [ConnectionID: WireHello] = [:]
    var isConnected: Bool { !clients.isEmpty }
    var chromeVersion: String? {
        clients.values.compactMap(\.userAgent).compactMap(Self.chromeVersion(in:)).first
    }
    /// Chrome is running an extension other than the one bundled with this
    /// app, and it didn't update itself: too old to do so, or loaded from
    /// another folder.
    var hasOutdatedExtension: Bool {
        clients.values.contains { hello in
            if hello.version < 2 { return true }
            guard let bundled = bundledExtension, let running = hello.extensionVersion else { return false }
            return running != bundled.version || hello.extensionBuild != bundled.build
        }
    }

    // Browser state
    private var windowsByClient: [ConnectionID: [WireWindow]] = [:]
    private(set) var windows: [WireWindow] = []
    private(set) var tabsById: [Int: WireTab] = [:]
    private(set) var windowsById: [Int: WireWindow] = [:]

    // Groups & UI
    var groups: [TrafficGroup] = [] {
        didSet {
            scheduleSave()
            sendWatchConfig()
        }
    }
    var selection: SidebarItem? = .allTabs

    /// Off: the extension removes every listener. Nothing is observed.
    var isRecording = true {
        didSet { sendWatchConfig() }
    }

    /// Off: Chrome isn't asked for headers or request bodies at all.
    var captureFullDetails = UserDefaults.standard.object(forKey: "captureFullDetails") == nil || UserDefaults.standard.bool(forKey: "captureFullDetails") {
        didSet {
            UserDefaults.standard.set(captureFullDetails, forKey: "captureFullDetails")
            sendWatchConfig()
        }
    }

    // Traffic
    @ObservationIgnored let traffic = TrafficStore()
    /// Updated at most once a second so the sidebar isn't redrawn per batch.
    private(set) var totalRequests = 0

    @ObservationIgnored private var server: BridgeServer?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var countTask: Task<Void, Never>?
    @ObservationIgnored private var lastSentConfig: WatchConfig?
    /// Live titles of members, written into `groups` only when a tab closes or
    /// the app quits, so title changes don't redraw and re-save every group.
    @ObservationIgnored private var lastKnown: [MemberRef: GroupMember] = [:]
    @ObservationIgnored private var seenTabs: Set<Int> = []
    @ObservationIgnored private var seenWindows: Set<Int> = []
    /// Set after the first snapshot: tabs open before then are never auto-followed.
    @ObservationIgnored private var hasTabBaseline = false
    @ObservationIgnored private(set) var extensionFolder: URL?
    @ObservationIgnored private var bundledExtension: (version: String, build: String?)?

    @ObservationIgnored private let debugLog = ProcessInfo.processInfo.environment["OBEXIS_DEBUG"] != nil
    /// Testing aid: create a group from tabs on this domain at first snapshot.
    @ObservationIgnored private let debugGroupDomain = ProcessInfo.processInfo.environment["OBEXIS_DEBUG_GROUP"]

    init() {
        groups = Self.loadGroups()
        if let first = groups.first { selection = .group(first.id) }
        extensionFolder = ExtensionInstaller.install()
        bundledExtension = extensionFolder.flatMap(ExtensionInstaller.stamp(in:))
        let server = BridgeServer { [weak self] event in self?.handle(event) }
        self.server = server
        server.start()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveOnQuit() }
        }
    }

    // MARK: - Bridge events

    private func handle(_ event: BridgeServer.Event) {
        defer { if debugLog { log(event) } }
        switch event {
        case .listening:
            bridgeStatus = .listening
        case .failed(let message):
            bridgeStatus = .failed(message)
        case .connected:
            break
        case .disconnected(let id):
            clients[id] = nil
            windowsByClient[id] = nil
            rebuildBrowserState()
        case .message(let id, let message):
            switch message {
            case .hello(let hello):
                clients[id] = hello
                sendWatchConfig(to: id)
            case .snapshot(let windows):
                if clients[id] == nil { clients[id] = WireHello(version: 1) }
                windowsByClient[id] = windows
                rebuildBrowserState()
                refreshGroupsFromBrowser()
                discardUnreachableTraffic()
                hasTabBaseline = true
                createDebugGroupIfNeeded()
            case .net(let events):
                guard isRecording else { return }
                let legacy = (clients[id]?.version ?? 1) < 2
                traffic.apply(events,
                              windowForTab: { [tabsById] tabId in tabsById[tabId]?.windowId },
                              accept: legacy ? { [weak self] in self?.isWatched($0) ?? false } : nil)
                publishRequestCount()
            case .ping:
                break
            }
        }
    }

    private func rebuildBrowserState() {
        let all = windowsByClient.keys.sorted().flatMap { windowsByClient[$0] ?? [] }.sorted { $0.id < $1.id }
        guard all != windows else { return }
        windows = all
        var tabs: [Int: WireTab] = [:]
        var byId: [Int: WireWindow] = [:]
        for window in all {
            byId[window.id] = window
            for tab in window.tabs { tabs[tab.id] = tab }
        }
        tabsById = tabs
        windowsById = byId
    }

    /// Remembers live titles and pulls in new tabs/popups opened from members.
    /// Only touches `groups` when a member closes or a new tab is followed.
    private func refreshGroupsFromBrowser() {
        var closed: [MemberRef: GroupMember] = [:]
        for ref in Set(groups.flatMap { $0.members.map(\.ref) }) where ref != .background {
            if isLive(ref) {
                lastKnown[ref] = makeMember(ref)
            } else if let known = lastKnown.removeValue(forKey: ref) {
                closed[ref] = known
            }
        }

        var updated = groups
        for index in updated.indices {
            for memberIndex in updated[index].members.indices {
                if let known = closed[updated[index].members[memberIndex].ref] {
                    updated[index].members[memberIndex] = known
                }
            }
            guard updated[index].followOpenedTabs, hasTabBaseline else { continue }
            // Only tabs that just appeared, like the extension: a tab opened from
            // a member last week shouldn't join when you create the group today.
            for tab in windows.flatMap(\.tabs) where !seenTabs.contains(tab.id) {
                let group = updated[index]
                guard let opener = tab.openerTabId,
                      !group.dismissedTabs.contains(tab.id),
                      !covers(group, tab: tab),
                      let openerTab = tabsById[opener],
                      covers(group, tab: openerTab)
                else { continue }
                updated[index].members.append(makeMember(.tab(tab.id)))
            }
        }
        if updated != groups { groups = updated }
    }

    private func covers(_ group: TrafficGroup, tab: WireTab) -> Bool {
        group.contains(.tab(tab.id)) || group.contains(.window(tab.windowId))
    }

    /// Drops captured history for tabs/windows that closed and aren't in a group.
    private func discardUnreachableTraffic() {
        let liveTabs = Set(tabsById.keys)
        let liveWindows = Set(windowsById.keys)
        seenTabs.formUnion(liveTabs)
        seenWindows.formUnion(liveWindows)

        var memberTabs: Set<Int> = []
        var memberWindows: Set<Int> = []
        for member in groups.flatMap(\.members) {
            switch member.ref {
            case .tab(let id): memberTabs.insert(id)
            case .window(let id): memberWindows.insert(id)
            case .background: break
            }
        }
        let goneTabs = seenTabs.subtracting(liveTabs).subtracting(memberTabs)
        let goneWindows = seenWindows.subtracting(liveWindows).subtracting(memberWindows)
        guard !goneTabs.isEmpty || !goneWindows.isEmpty else { return }
        traffic.discard(tabs: goneTabs, windows: goneWindows)
        seenTabs.subtract(goneTabs)
        seenWindows.subtract(goneWindows)
    }

    private func publishRequestCount() {
        guard countTask == nil else { return }
        countTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            self.totalRequests = self.traffic.totalCount
            self.countTask = nil
        }
    }

    // MARK: - What the extension watches

    var watchConfig: WatchConfig {
        var config = WatchConfig(full: captureFullDetails)
        guard isRecording else { return config }
        for group in groups {
            for member in group.members {
                switch member.ref {
                case .tab(let id):
                    config.tabs.insert(id)
                    if group.followOpenedTabs { config.followTabs.insert(id) }
                case .window(let id):
                    config.windows.insert(id)
                    if group.followOpenedTabs { config.followWindows.insert(id) }
                case .background:
                    config.background = true
                }
            }
            if group.followOpenedTabs { config.ignore.formUnion(group.dismissedTabs) }
        }
        return config
    }

    private func sendWatchConfig(to client: ConnectionID? = nil) {
        guard let server else { return }
        let config = watchConfig
        if let client {
            server.send(.configure(config), to: client)
        } else {
            guard config != lastSentConfig else { return }
            server.send(.configure(config))
        }
        lastSentConfig = config
        if debugLog {
            debug("configure: tabs \(config.tabs.sorted()) windows \(config.windows.sorted()) background \(config.background) follow \(config.followTabs.sorted())/\(config.followWindows.sorted()) full \(config.full)")
        }
    }

    /// Whether a request event belongs to something in a group (used to filter
    /// an outdated extension that still sends everything).
    private func isWatched(_ event: WireNetEvent) -> Bool {
        let config = lastSentConfig ?? watchConfig
        guard let tab = event.tab else { return false }
        if tab < 0 { return config.background }
        if config.tabs.contains(tab) { return true }
        let window = event.win ?? tabsById[tab]?.windowId
        return window.map(config.windows.contains) ?? false
    }

    /// Whether this tab's traffic is being captured right now.
    /// Reads `groups` and `isRecording`, so views showing it update with them.
    func isTracked(tabId: Int) -> Bool {
        let config = watchConfig
        if config.tabs.contains(tabId) { return true }
        return tabsById[tabId].map { config.windows.contains($0.windowId) } ?? false
    }

    var isBackgroundTracked: Bool { watchConfig.background }

    // MARK: - Members

    func isLive(_ ref: MemberRef) -> Bool {
        switch ref {
        case .tab(let id): tabsById[id] != nil
        case .window(let id): windowsById[id] != nil
        case .background: isConnected
        }
    }

    func makeMember(_ ref: MemberRef) -> GroupMember {
        switch ref {
        case .tab(let id):
            let tab = tabsById[id]
            return GroupMember(
                ref: ref,
                title: tab?.title ?? "Tab \(id)",
                url: tab?.url ?? "",
                favIconUrl: tab?.favIconUrl,
                windowType: tab.flatMap { windowsById[$0.windowId]?.type }
            )
        case .window(let id):
            let window = windowsById[id]
            let active = window?.tabs.first(where: \.active) ?? window?.tabs.first
            return GroupMember(
                ref: ref,
                title: active?.title ?? "Window \(id)",
                url: active?.url ?? "",
                favIconUrl: active?.favIconUrl,
                windowType: window?.type
            )
        case .background:
            return GroupMember(ref: ref, title: "Background", url: "", favIconUrl: nil, windowType: nil)
        }
    }

    func requests(for ref: MemberRef) -> RequestList {
        switch ref {
        case .tab(let id): traffic.list(forTab: id)
        case .window(let id): traffic.list(forWindow: id)
        case .background: traffic.list(forTab: TrafficStore.backgroundTabID)
        }
    }

    // MARK: - Group editing

    @discardableResult
    func createGroup(named name: String, with refs: [MemberRef]) -> UUID {
        var group = TrafficGroup(name: name.isEmpty ? "Group \(groups.count + 1)" : name)
        group.members = refs.map(makeMember)
        groups.append(group)
        selection = .group(group.id)
        return group.id
    }

    func add(_ refs: [MemberRef], to groupID: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        for ref in refs where !groups[index].contains(ref) {
            groups[index].members.append(makeMember(ref))
            if case .tab(let id) = ref { groups[index].dismissedTabs.remove(id) }
        }
    }

    func remove(_ ref: MemberRef, from groupID: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[index].members.removeAll { $0.ref == ref }
        if case .tab(let id) = ref { groups[index].dismissedTabs.insert(id) }
    }

    func move(_ ref: MemberRef, in groupID: UUID, by offset: Int) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }),
              let from = groups[index].members.firstIndex(where: { $0.ref == ref })
        else { return }
        let to = from + offset
        guard groups[index].members.indices.contains(to) else { return }
        groups[index].members.swapAt(from, to)
    }

    func deleteGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        if selection == .group(id) { selection = groups.first.map { .group($0.id) } ?? .allTabs }
    }

    func group(_ id: UUID) -> TrafficGroup? {
        groups.first { $0.id == id }
    }

    func update(_ id: UUID, _ change: (inout TrafficGroup) -> Void) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        change(&groups[index])
    }

    func clearTraffic(in groupID: UUID) {
        guard let group = group(groupID) else { return }
        var tabs: [Int] = []
        var windows: [Int] = []
        for member in group.members {
            switch member.ref {
            case .tab(let id): tabs.append(id)
            case .window(let id): windows.append(id)
            case .background: tabs.append(TrafficStore.backgroundTabID)
            }
        }
        traffic.clear(tabs: tabs, windows: windows)
    }

    // MARK: - Chrome commands

    func focusInChrome(_ ref: MemberRef) {
        switch ref {
        case .tab(let id): server?.send(.focusTab(id))
        case .window(let id): server?.send(.focusWindow(id))
        case .background: break
        }
    }

    func reloadInChrome(tabId: Int) {
        server?.send(.reloadTab(tabId))
    }

    func refreshTabs() {
        server?.send(.requestSnapshot)
    }

    // MARK: - Persistence

    nonisolated private static var storageFolder: URL {
        if let home = ProcessInfo.processInfo.environment["OBEXIS_HOME"] {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Obexis", isDirectory: true)
    }

    nonisolated private static var groupsFile: URL { storageFolder.appendingPathComponent("groups.json") }

    private static func loadGroups() -> [TrafficGroup] {
        guard let data = try? Data(contentsOf: groupsFile) else { return [] }
        return (try? JSONDecoder().decode([TrafficGroup].self, from: data)) ?? []
    }

    private static func write(_ groups: [TrafficGroup]) {
        try? FileManager.default.createDirectory(at: storageFolder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(groups) {
            try? data.write(to: groupsFile, options: .atomic)
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = groups
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            Self.write(snapshot)
        }
    }

    /// Saves members with their latest titles so closed tabs keep a sensible header.
    private func saveOnQuit() {
        saveTask?.cancel()
        var final = groups
        for index in final.indices {
            for memberIndex in final[index].members.indices {
                if let known = lastKnown[final[index].members[memberIndex].ref] {
                    final[index].members[memberIndex] = known
                }
            }
        }
        Self.write(final)
    }

    nonisolated static var extensionInstallFolder: URL {
        storageFolder.appendingPathComponent("ChromeExtension", isDirectory: true)
    }

    private static func chromeVersion(in userAgent: String) -> String? {
        guard let range = userAgent.range(of: #"Chrome/[\d.]+"#, options: .regularExpression) else { return nil }
        return String(userAgent[range].dropFirst("Chrome/".count))
    }

    // MARK: - Debugging (OBEXIS_DEBUG=1)

    private func debug(_ line: String) {
        FileHandle.standardError.write(Data(("[obexis] " + line + "\n").utf8))
    }

    private func log(_ event: BridgeServer.Event) {
        switch event {
        case .message(let id, .snapshot(let windows)):
            let tabs = windows.flatMap(\.tabs).map { "\($0.id)@\($0.windowId):\($0.url.pageDomain)" }
            debug("#\(id) snapshot: \(windows.count) windows [\(windows.map { "\($0.id):\($0.type)" }.joined(separator: " "))] tabs \(tabs.joined(separator: " "))")
        case .message(let id, .net(let events)):
            var perTab: [Int: Int] = [:]
            for e in events where e.k == "req" { perTab[e.tab ?? -99, default: 0] += 1 }
            let withHeaders = events.filter { $0.k == "sent" || $0.k == "headers" }.count
            let full = events.filter { $0.k == "req" && $0.full == true }.count
            let bodies = events.filter { $0.body != nil }.count
            debug("#\(id) net: \(events.count) events, new requests by tab \(perTab.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }), header events \(withHeaders), full \(full), bodies \(bodies)")
        case .message(_, .ping):
            break
        case .message(let id, .hello(let hello)):
            debug("#\(id) hello: protocol \(hello.version), extension \(hello.extensionVersion ?? "?") build \(hello.extensionBuild ?? "-")")
        default:
            debug("\(event)")
        }
    }

    private func createDebugGroupIfNeeded() {
        guard let domain = debugGroupDomain, groups.isEmpty else { return }
        let refs = windows.flatMap(\.tabs).filter { $0.url.pageDomain.contains(domain) }.map { MemberRef.tab($0.id) }
        guard !refs.isEmpty else { return }
        createGroup(named: "debug \(domain)", with: refs)
    }
}

/// Copies the bundled extension to a stable folder the user can "Load unpacked"
/// from, so rebuilding or moving the app doesn't break Chrome's reference to it.
enum ExtensionInstaller {
    static func bundledFolder() -> URL? {
        if let url = Bundle.main.url(forResource: "ChromeExtension", withExtension: nil) {
            return url
        }
        // `swift run` from a checkout: Sources/Obexis/Model/AppStore.swift -> repo root.
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let candidate = repo.appendingPathComponent("ChromeExtension")
        return FileManager.default.fileExists(atPath: candidate.appendingPathComponent("manifest.json").path) ? candidate : nil
    }

    /// The version and build stamp in an extension folder's manifest.
    static func stamp(in folder: URL) -> (version: String, build: String?)? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = json["version"] as? String
        else { return nil }
        return (version, json["version_name"] as? String)
    }

    static func install() -> URL? {
        guard let source = bundledFolder() else { return nil }
        let destination = AppStore.extensionInstallFolder
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
            let enumerator = fm.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey])
            while let item = enumerator?.nextObject() as? URL {
                let relative = item.path.replacingOccurrences(of: source.path + "/", with: "")
                let target = destination.appendingPathComponent(relative)
                if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                } else if fm.contents(atPath: item.path) != fm.contents(atPath: target.path) {
                    try? fm.removeItem(at: target)
                    try fm.copyItem(at: item, to: target)
                }
            }
            return destination
        } catch {
            return source
        }
    }
}
