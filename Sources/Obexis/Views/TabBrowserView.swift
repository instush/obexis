import SwiftUI

/// Lists every Chrome window and tab, filterable by domain, for building groups.
struct TabBrowserView: View {
    enum Mode: Equatable {
        case browse
        case addTo(UUID)
    }

    let mode: Mode

    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: Set<MemberRef> = []
    @State private var naming = false
    @State private var newGroupName = ""

    var body: some View {
        VStack(spacing: 0) {
            filterBar
            Divider()
            if store.windows.isEmpty {
                emptyState
            } else {
                tabList
            }
            Divider()
            actionBar
        }
        .navigationTitle(mode == .browse ? "Tabs & Windows" : "Add to \(targetGroup?.name ?? "Group")")
        .alert("New Group", isPresented: $naming) {
            TextField("Name", text: $newGroupName)
            Button("Create") {
                store.createGroup(named: newGroupName.trimmingCharacters(in: .whitespaces), with: orderedSelection)
                selection.removeAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(selection.count) column\(selection.count == 1 ? "" : "s") — one per tab or window.")
        }
    }

    // MARK: - Filter bar

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease")
                    .foregroundStyle(.secondary)
                TextField("Filter by domain, title or URL", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.6)))

            if !domains.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(domains, id: \.domain) { item in
                            DomainChip(domain: item.domain, count: item.count, isOn: query == item.domain) {
                                query = query == item.domain ? "" : item.domain
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
    }

    private var domains: [(domain: String, count: Int)] {
        var counts: [String: Int] = [:]
        for tab in store.windows.flatMap(\.tabs) {
            let domain = tab.url.pageDomain
            if !domain.isEmpty { counts[domain, default: 0] += 1 }
        }
        return counts.map { ($0.key, $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.domain < $1.domain }
    }

    // MARK: - List

    private var tabList: some View {
        List {
            ForEach(Array(visibleWindows.enumerated()), id: \.element.window.id) { _, entry in
                Section {
                    ForEach(entry.tabs, id: \.id) { tab in
                        TabRow(
                            tab: tab,
                            isSelected: isChecked(.tab(tab.id)),
                            isLocked: isLocked(.tab(tab.id)),
                            groups: groupNames(containing: .tab(tab.id))
                        ) {
                            toggle(.tab(tab.id))
                        }
                    }
                } header: {
                    WindowHeader(
                        window: entry.window,
                        label: label(for: entry.window),
                        matchingCount: entry.tabs.count,
                        isSelected: isChecked(.window(entry.window.id)),
                        isLocked: isLocked(.window(entry.window.id)),
                        groups: groupNames(containing: .window(entry.window.id)),
                        toggle: { toggle(.window(entry.window.id)) },
                        selectTabs: {
                            for tab in entry.tabs where !isLocked(.tab(tab.id)) { selection.insert(.tab(tab.id)) }
                        }
                    )
                }
            }

            if query.isEmpty {
                Section("Without a tab") {
                    BackgroundRow(
                        count: store.isBackgroundTracked ? store.traffic.list(forTab: TrafficStore.backgroundTabID).items.count : nil,
                        isSelected: isChecked(.background),
                        isLocked: isLocked(.background),
                        groups: groupNames(containing: .background)
                    ) {
                        toggle(.background)
                    }
                }
            }
        }
        .listStyle(.inset)
        .alternatingRowBackgrounds()
        .overlay {
            if visibleWindows.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }

    private struct WindowEntry {
        var window: WireWindow
        var tabs: [WireTab]
    }

    private var visibleWindows: [WindowEntry] {
        store.windows.compactMap { window in
            let tabs = window.tabs.filter(matches)
            return tabs.isEmpty ? nil : WindowEntry(window: window, tabs: tabs)
        }
    }

    private func matches(_ tab: WireTab) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return tab.url.pageDomain.localizedCaseInsensitiveContains(q)
            || tab.title.localizedCaseInsensitiveContains(q)
            || tab.url.localizedCaseInsensitiveContains(q)
    }

    private func label(for window: WireWindow) -> String {
        let sameType = store.windows.filter { $0.type == window.type }
        let number = (sameType.firstIndex { $0.id == window.id } ?? 0) + 1
        let kind: String = switch window.type {
        case "popup": "Popup"
        case "app": "App Window"
        case "devtools": "DevTools"
        case "panel": "Panel"
        default: "Window"
        }
        return sameType.count > 1 ? "\(kind) \(number)" : kind
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(store.isConnected ? "No Tabs" : "Chrome Isn't Connected", systemImage: "macwindow.badge.plus")
        } description: {
            Text(store.isConnected
                 ? "Open a page in Chrome and it will appear here."
                 : "Install the Obexis Bridge extension in Chrome. Use Set Up… at the bottom of the sidebar.")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions

    private var actionBar: some View {
        HStack(spacing: 10) {
            Text(selection.isEmpty ? "Select tabs or whole windows to group them." : "\(selection.count) selected")
                .foregroundStyle(.secondary)
            if !selection.isEmpty {
                Button("Clear") { selection.removeAll() }
                    .buttonStyle(.link)
            }
            Spacer()
            Button("Select All Matching") {
                for entry in visibleWindows {
                    for tab in entry.tabs where !isLocked(.tab(tab.id)) { selection.insert(.tab(tab.id)) }
                }
            }
            .disabled(visibleWindows.isEmpty)

            switch mode {
            case .browse:
                Menu("Add to Group") {
                    ForEach(store.groups) { group in
                        Button(group.name) {
                            store.add(orderedSelection, to: group.id)
                            store.selection = .group(group.id)
                            selection.removeAll()
                        }
                    }
                }
                .fixedSize()
                .disabled(selection.isEmpty || store.groups.isEmpty)

                Button("New Group…") {
                    newGroupName = suggestedName
                    naming = true
                }
                .buttonStyle(.borderedProminent)
                .disabled(selection.isEmpty)

            case .addTo(let id):
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add \(selection.count)") {
                    store.add(orderedSelection, to: id)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(selection.isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var targetGroup: TrafficGroup? {
        if case .addTo(let id) = mode { return store.group(id) }
        return nil
    }

    private func isLocked(_ ref: MemberRef) -> Bool {
        targetGroup?.contains(ref) ?? false
    }

    private func isChecked(_ ref: MemberRef) -> Bool {
        selection.contains(ref) || isLocked(ref)
    }

    private func toggle(_ ref: MemberRef) {
        guard !isLocked(ref) else { return }
        if selection.contains(ref) { selection.remove(ref) } else { selection.insert(ref) }
    }

    private func groupNames(containing ref: MemberRef) -> [String] {
        guard mode == .browse else { return [] }
        return store.groups.filter { $0.contains(ref) }.map(\.name)
    }

    /// Selection in on-screen order (window, then tab index) so columns match Chrome.
    private var orderedSelection: [MemberRef] {
        var ordered: [MemberRef] = []
        for window in store.windows {
            if selection.contains(.window(window.id)) { ordered.append(.window(window.id)) }
            for tab in window.tabs where selection.contains(.tab(tab.id)) { ordered.append(.tab(tab.id)) }
        }
        if selection.contains(.background) { ordered.append(.background) }
        return ordered
    }

    private var suggestedName: String {
        var counts: [String: Int] = [:]
        for ref in selection {
            switch ref {
            case .tab(let id): if let tab = store.tabsById[id] { counts[tab.url.pageDomain, default: 0] += 1 }
            case .window(let id): for tab in store.windowsById[id]?.tabs ?? [] { counts[tab.url.pageDomain, default: 0] += 1 }
            case .background: break
            }
        }
        return counts.filter { !$0.key.isEmpty }.max { $0.value < $1.value }?.key ?? "Group \(store.groups.count + 1)"
    }
}

// MARK: - Rows

private struct TabRow: View {
    @Environment(AppStore.self) private var store
    let tab: WireTab
    let isSelected: Bool
    let isLocked: Bool
    let groups: [String]
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { isSelected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(isLocked)
            Favicon(urlString: tab.favIconUrl)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(tab.title.isEmpty ? tab.url : tab.title)
                        .lineLimit(1)
                    if tab.active {
                        Text("active")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if tab.audible {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(tab.url)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            ForEach(groups, id: \.self) { name in
                GroupTag(name: name)
            }
            if store.isTracked(tabId: tab.id) {
                RequestCountBadge(count: store.traffic.list(forTab: tab.id).items.count)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .contextMenu {
            Button("Show in Chrome") { store.focusInChrome(.tab(tab.id)) }
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tab.url, forType: .string)
            }
        }
        .opacity(isLocked ? 0.6 : 1)
    }
}

private struct WindowHeader: View {
    @Environment(AppStore.self) private var store
    let window: WireWindow
    let label: String
    let matchingCount: Int
    let isSelected: Bool
    let isLocked: Bool
    let groups: [String]
    let toggle: () -> Void
    let selectTabs: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { isSelected }, set: { _ in toggle() })) {
                HStack(spacing: 6) {
                    Image(systemName: window.type == "popup" ? "macwindow.badge.plus" : "macwindow")
                    Text(label)
                        .font(.headline)
                    if window.incognito {
                        Text("Incognito")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(.purple.opacity(0.2)))
                    }
                    if window.focused {
                        Text("focused")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .toggleStyle(.checkbox)
            .disabled(isLocked)
            .help("Add the whole window as one column. It includes tabs opened in it later.")

            Text(matchingCount == window.tabs.count ? "\(window.tabs.count) tabs" : "\(matchingCount) of \(window.tabs.count) tabs")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            ForEach(groups, id: \.self) { GroupTag(name: $0) }
            Button("Select Tabs", action: selectTabs)
                .buttonStyle(.link)
                .font(.caption)
            Button {
                store.focusInChrome(.window(window.id))
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .buttonStyle(.borderless)
            .help("Bring this window to the front in Chrome")
        }
        .padding(.vertical, 4)
    }
}

private struct BackgroundRow: View {
    let count: Int?
    let isSelected: Bool
    let isLocked: Bool
    let groups: [String]
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(get: { isSelected }, set: { _ in toggle() }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(isLocked)
            Image(systemName: "gearshape.2")
                .frame(width: 14)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Background requests")
                Text("Service workers, extensions and other requests not tied to a tab")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            ForEach(groups, id: \.self) { GroupTag(name: $0) }
            if let count { RequestCountBadge(count: count) }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
    }
}

private struct DomainChip: View {
    let domain: String
    let count: Int
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(domain)
                Text("\(count)")
                    .foregroundStyle(isOn ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
            }
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary.opacity(0.7))))
            .foregroundStyle(isOn ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

struct GroupTag: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.tint.opacity(0.15)))
            .foregroundStyle(.tint)
    }
}

struct RequestCountBadge: View {
    let count: Int

    var body: some View {
        Text(count.formatted())
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(minWidth: 36, alignment: .trailing)
            .help("\(count) requests captured")
    }
}
