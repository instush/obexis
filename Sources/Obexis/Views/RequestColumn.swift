import SwiftUI

/// One tab, popup, window or background source: a header and its requests.
struct RequestColumn: View {
    let member: GroupMember
    let groupID: UUID
    let width: Double
    let filterText: String
    let kind: ResourceKind
    let follow: Bool
    @Binding var selection: NetRequest?

    @Environment(AppStore.self) private var store
    @State private var feed = ColumnFeed()

    var body: some View {
        let list = store.requests(for: member.ref)
        let items = feed.items(from: list, kind: kind, text: filterText)

        VStack(spacing: 0) {
            ColumnHeader(member: member, groupID: groupID, shown: items.count, total: list.items.count)
            Divider()
            ScrollViewReader { proxy in
                List(items, selection: selectionBinding(in: items)) { request in
                    RequestRow(request: request)
                        .tag(request.id)
                }
                .listStyle(.plain)
                .alternatingRowBackgrounds()
                .environment(\.defaultMinListRowHeight, 20)
                .overlay {
                    if items.isEmpty { emptyState(hasAny: !list.items.isEmpty) }
                }
                .onChange(of: items.last?.id) { _, lastID in
                    guard follow, let lastID else { return }
                    // Scroll after the list has applied this update.
                    DispatchQueue.main.async { proxy.scrollTo(lastID, anchor: .bottom) }
                }
                .onAppear {
                    guard follow, let lastID = items.last?.id else { return }
                    DispatchQueue.main.async { proxy.scrollTo(lastID, anchor: .bottom) }
                }
            }
        }
        .frame(width: width)
    }

    @ViewBuilder
    private func emptyState(hasAny: Bool) -> some View {
        if hasAny {
            Text("No matching requests")
                .font(.callout)
                .foregroundStyle(.tertiary)
        } else {
            VStack(spacing: 8) {
                Text(store.isRecording ? "No requests yet" : "Recording is paused")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if store.isRecording, case .tab(let id) = member.ref, store.isLive(member.ref) {
                    Text("Capturing starts when a tab joins a group.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Button("Reload Tab") { store.reloadInChrome(tabId: id) }
                        .controlSize(.small)
                }
            }
            .multilineTextAlignment(.center)
            .padding()
        }
    }

    /// Every column shares one selected request; a column only claims a
    /// selection that's in its own list, so it never clears another column's.
    private func selectionBinding(in items: [NetRequest]) -> Binding<NetRequest.ID?> {
        Binding(
            get: { selection?.id },
            set: { id in
                guard let id, let request = items.first(where: { $0.id == id }) else { return }
                selection = request
            }
        )
    }
}

/// Keeps a column's filtered requests and, on each update, only looks at the
/// requests that arrived since last time instead of re-filtering everything.
@MainActor
final class ColumnFeed {
    private var filtered: [NetRequest] = []
    private var consumed = 0
    private var resets = -1
    private var key = ""

    func items(from list: RequestList, kind: ResourceKind, text: String) -> [NetRequest] {
        let source = list.items
        if kind == .all && text.isEmpty {
            key = ""
            return source
        }
        func keep(_ request: NetRequest) -> Bool {
            (kind == .all || request.resourceKind == kind) && request.matches(text)
        }
        let newKey = kind.rawValue + "\u{1}" + text
        // A status filter ("404") can match a request only after it finishes.
        let dependsOnStatus = !text.isEmpty && text.allSatisfy(\.isNumber)
        if newKey != key || list.resets != resets || dependsOnStatus || consumed > source.count {
            filtered = source.filter(keep)
            key = newKey
            resets = list.resets
        } else if consumed < source.count {
            filtered.append(contentsOf: source[consumed...].filter(keep))
        }
        consumed = source.count
        return filtered
    }
}

private struct ColumnHeader: View {
    let member: GroupMember
    let groupID: UUID
    let shown: Int
    let total: Int

    @Environment(AppStore.self) private var store

    var body: some View {
        let info = store.isLive(member.ref) ? store.makeMember(member.ref) : member
        let isLive = store.isLive(member.ref)

        HStack(alignment: .top, spacing: 8) {
            icon(info)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.title.isEmpty ? info.url : info.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(isLive ? .primary : .secondary)
                HStack(spacing: 5) {
                    KindBadge(text: kindLabel(info), tint: kindTint)
                    if !isLive {
                        KindBadge(text: "Closed", tint: .gray)
                    }
                    Text(detail(info))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(shown == total ? "\(total.formatted()) requests" : "\(shown.formatted()) of \(total.formatted()) requests")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            Menu {
                Button("Show in Chrome") { store.focusInChrome(member.ref) }
                    .disabled(!isLive || member.ref == .background)
                if case .tab(let id) = member.ref {
                    Button("Reload Tab in Chrome") { store.reloadInChrome(tabId: id) }
                        .disabled(!isLive)
                }
                if !info.url.isEmpty {
                    Button("Copy Page URL") { copyToPasteboard(info.url) }
                }
                Divider()
                Button("Move Left") { store.move(member.ref, in: groupID, by: -1) }
                Button("Move Right") { store.move(member.ref, in: groupID, by: 1) }
                Divider()
                Button("Remove from Group", role: .destructive) { store.remove(member.ref, from: groupID) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: 18, height: 18)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.focusInChrome(member.ref) }
        .help(info.url.isEmpty ? info.title : info.url)
    }

    @ViewBuilder
    private func icon(_ info: GroupMember) -> some View {
        switch member.ref {
        case .background:
            Image(systemName: "gearshape.2")
                .frame(width: 16, height: 16)
                .foregroundStyle(.secondary)
        case .window:
            Image(systemName: info.windowType == "popup" ? "macwindow.badge.plus" : "macwindow")
                .frame(width: 16, height: 16)
                .foregroundStyle(.secondary)
        case .tab:
            Favicon(urlString: info.favIconUrl, size: 16)
        }
    }

    private func kindLabel(_ info: GroupMember) -> String {
        switch member.ref {
        case .background: "Background"
        case .window: info.windowType == "popup" ? "Popup Window" : "Window"
        case .tab: info.windowType == "popup" ? "Popup" : "Tab"
        }
    }

    private var kindTint: Color {
        switch member.ref {
        case .background: .gray
        case .window: .purple
        case .tab: .blue
        }
    }

    private func detail(_ info: GroupMember) -> String {
        if case .window(let id) = member.ref, let window = store.windowsById[id] {
            return "\(window.tabs.count) tab\(window.tabs.count == 1 ? "" : "s") · \(info.url.pageDomain)"
        }
        if member.ref == .background { return "no tab" }
        return info.url.pageDomain
    }
}

private struct KindBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(tint.opacity(0.15)))
            .foregroundStyle(tint)
    }
}

/// A request shown the way Chrome's Network panel names it.
struct RequestRow: View {
    let request: NetRequest

    var body: some View {
        Text(request.name)
            .font(.system(size: 12, weight: request.isDocument ? .semibold : .regular))
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(request.url)
            .contextMenu {
                Button("Copy URL") { copyToPasteboard(request.url) }
                Button("Copy as cURL") { copyToPasteboard(request.curlCommand) }
            }
    }

    private var color: Color {
        if request.isError { return .red }
        if request.state == .pending { return .secondary }
        return .primary
    }
}

func copyToPasteboard(_ string: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(string, forType: .string)
}

extension NetRequest {
    var curlCommand: String {
        func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var parts = ["curl", quote(url)]
        if method != "GET" { parts.append("-X \(method)") }
        for header in requestHeaders {
            parts.append("-H \(quote("\(header.name): \(header.value ?? "")"))")
        }
        if let body = requestBody {
            if let text = body.text {
                parts.append("--data-raw \(quote(text))")
            } else if let form = body.form {
                for (key, values) in form.sorted(by: { $0.key < $1.key }) {
                    for value in values { parts.append("--data-urlencode \(quote("\(key)=\(value)"))") }
                }
            }
        }
        return parts.joined(separator: " \\\n  ")
    }
}
