import SwiftUI

/// A group of tabs/windows shown side by side: one column of requests each.
struct GroupView: View {
    let groupID: UUID

    @Environment(AppStore.self) private var store
    @State private var follow = true
    @State private var selectedRequest: NetRequest?
    @State private var showInspector = ProcessInfo.processInfo.environment["OBEXIS_SNAPSHOT_INSPECTOR"] != nil
    @State private var addingTabs = false

    var body: some View {
        if let group = store.group(groupID) {
            content(group)
        }
    }

    private func subtitle(for group: TrafficGroup) -> String {
        var parts = ["\(group.members.count) column\(group.members.count == 1 ? "" : "s")"]
        if !store.isRecording { parts.append("paused") }
        else if !store.captureFullDetails { parts.append("basic details") }
        return parts.joined(separator: " · ")
    }

    private func content(_ group: TrafficGroup) -> some View {
        VStack(spacing: 0) {
            RequestFilterBar(
                text: Binding(get: { group.filterText }, set: { value in store.update(groupID) { $0.filterText = value } }),
                kind: Binding(get: { group.resourceFilter }, set: { value in store.update(groupID) { $0.resourceFilter = value } })
            )
            Divider()
            if group.members.isEmpty {
                ContentUnavailableView {
                    Label("No Tabs in This Group", systemImage: "rectangle.split.3x1")
                } description: {
                    Text("Each tab, popup or window you add becomes a column of its network traffic.")
                } actions: {
                    Button("Add Tabs…") { addingTabs = true }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(group.members) { member in
                            RequestColumn(
                                member: member,
                                groupID: groupID,
                                width: group.columnWidth,
                                filterText: group.filterText.trimmingCharacters(in: .whitespaces),
                                kind: group.resourceFilter,
                                follow: follow,
                                selection: $selectedRequest
                            )
                            Divider()
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
        .navigationTitle(group.name)
        .navigationSubtitle(subtitle(for: group))
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $follow) {
                    Label("Follow New Requests", systemImage: "arrow.down.to.line")
                }
                .help("Keep each column scrolled to its newest request")

                Button {
                    store.clearTraffic(in: groupID)
                    selectedRequest = nil
                } label: {
                    Label("Clear", systemImage: "trash")
                }
                .help("Clear captured requests for these columns")

                Menu {
                    Picker("Column Width", selection: Binding(
                        get: { group.columnWidth },
                        set: { width in store.update(groupID) { $0.columnWidth = width } }
                    )) {
                        Text("Narrow").tag(200.0)
                        Text("Medium").tag(280.0)
                        Text("Wide").tag(380.0)
                        Text("Extra Wide").tag(520.0)
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Auto-Add Tabs & Popups Opened From These", isOn: Binding(
                        get: { group.followOpenedTabs },
                        set: { value in store.update(groupID) { $0.followOpenedTabs = value } }
                    ))
                    Divider()
                    Button("Delete Group", role: .destructive) { store.deleteGroup(groupID) }
                } label: {
                    Label("Group Options", systemImage: "ellipsis.circle")
                }

                Button {
                    addingTabs = true
                } label: {
                    Label("Add Tabs", systemImage: "plus.rectangle.on.rectangle")
                }
                .help("Add tabs, popups or windows to this group")

                Button {
                    showInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .help("Show request details")
            }
        }
        .inspector(isPresented: $showInspector) {
            RequestInspector(request: selectedRequest)
                .inspectorColumnWidth(min: 300, ideal: 400, max: 700)
        }
        .onChange(of: selectedRequest?.id) { _, id in
            if id != nil { showInspector = true }
        }
        .sheet(isPresented: $addingTabs) {
            TabBrowserView(mode: .addTo(groupID))
                .frame(width: 780, height: 580)
        }
    }
}

// MARK: - Filter bar

struct RequestFilterBar: View {
    @Binding var text: String
    @Binding var kind: ResourceKind

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease")
                    .foregroundStyle(.secondary)
                TextField("Filter URL, method or status", text: $text)
                    .textFieldStyle(.plain)
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: 280)
            .background(RoundedRectangle(cornerRadius: 7).fill(.quaternary.opacity(0.6)))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(ResourceKind.allCases) { option in
                        Button {
                            kind = option
                        } label: {
                            Text(option.rawValue)
                                .font(.caption.weight(kind == option ? .semibold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(kind == option ? AnyShapeStyle(.tint.opacity(0.18)) : AnyShapeStyle(.clear))
                                )
                                .foregroundStyle(kind == option ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
