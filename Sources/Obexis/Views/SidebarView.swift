import SwiftUI

struct SidebarView: View {
    @Environment(AppStore.self) private var store
    @State private var renaming: UUID?
    @State private var renameText = ""
    @State private var showingSetup = false

    var body: some View {
        @Bindable var store = store
        List(selection: $store.selection) {
            Section("Chrome") {
                Label("Tabs & Windows", systemImage: "macwindow.on.rectangle")
                    .badge(store.tabsById.count)
                    .tag(SidebarItem.allTabs)
            }

            Section("Groups") {
                ForEach(store.groups) { group in
                    Label {
                        HStack(spacing: 4) {
                            Text(group.name)
                            if group.hasActiveFilter {
                                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .help("This group has a request filter")
                            }
                        }
                    } icon: {
                        Image(systemName: "rectangle.split.3x1")
                    }
                        .badge(group.members.count)
                        .tag(SidebarItem.group(group.id))
                        .contextMenu {
                            Button("Rename…") {
                                renameText = group.name
                                renaming = group.id
                            }
                            Button("Delete Group", role: .destructive) {
                                store.deleteGroup(group.id)
                            }
                        }
                }
                if store.groups.isEmpty {
                    Text("Select tabs in Tabs & Windows, then choose New Group.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                UpdateBanner()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                Divider()
                ConnectionStatusView(showingSetup: $showingSetup)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .background(.bar)
        }
        .toolbar {
            ToolbarItem {
                Button {
                    store.createGroup(named: "", with: [])
                } label: {
                    Label("New Group", systemImage: "plus")
                }
                .help("New empty group")
            }
        }
        .alert("Rename Group", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let id = renaming {
                    store.update(id) { $0.name = renameText.trimmingCharacters(in: .whitespaces) }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .sheet(isPresented: $showingSetup) {
            SetupView()
        }
        .task {
            // First run: offer setup if Chrome hasn't connected shortly after launch.
            try? await Task.sleep(for: .seconds(2))
            if !store.isConnected && store.groups.isEmpty { showingSetup = true }
        }
    }
}

struct ConnectionStatusView: View {
    @Environment(AppStore.self) private var store
    @Binding var showingSetup: Bool

    var body: some View {
        @Bindable var store = store
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.medium))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                if !store.isConnected {
                    Button("Set Up…") { showingSetup = true }
                        .controlSize(.small)
                }
            }

            if store.hasOutdatedExtension {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        // A line limit, not fixedSize: an always-unwrapped text makes the
                        // sidebar report a huge minimum height and shifts the window's content.
                        Text("Reload Obexis Bridge in chrome://extensions (↻) to finish updating it.")
                            .font(.caption)
                            .lineLimit(3)
                        Button("Copy Address") { copyToPasteboard("chrome://extensions") }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
            }

            HStack(spacing: 14) {
                Toggle("Record", isOn: $store.isRecording)
                    .help("Off: the extension stops watching every tab until you turn it back on.")
                Toggle("Full details", isOn: $store.captureFullDetails)
                    .help("Off: Chrome isn't asked for headers or request bodies. You still get names, status and timing.")
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
            .font(.caption)
        }
    }

    private var color: Color {
        switch store.bridgeStatus {
        case .failed: .red
        case .starting: .gray
        case .listening: store.isConnected ? .green : .orange
        }
    }

    private var title: String {
        switch store.bridgeStatus {
        case .failed: "Bridge unavailable"
        case .starting: "Starting…"
        case .listening: store.isConnected ? "Connected to Chrome" : "Waiting for Chrome"
        }
    }

    private var subtitle: String {
        switch store.bridgeStatus {
        case .failed(let message): return message
        case .starting: return "Opening 127.0.0.1:\(BridgeServer.port)"
        case .listening:
            guard store.isConnected else { return "Install the Obexis Bridge extension" }
            let version = store.chromeVersion.map { "Chrome \($0) · " } ?? ""
            let recording = store.isRecording ? "" : " · paused"
            return "\(version)\(store.totalRequests.formatted()) requests\(recording)"
        }
    }
}

struct SetupView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect Chrome")
                        .font(.title2.weight(.semibold))
                    Text("Obexis sees Chrome's traffic through a small extension that talks only to this Mac (127.0.0.1:\(BridgeServer.port)).")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                step(1, "Open **chrome://extensions** in Chrome.") {
                    Button("Copy Address") { copy("chrome://extensions") }
                }
                step(2, "Turn on **Developer mode** (top-right switch).")
                step(3, "Click **Load unpacked** and choose the Obexis Bridge folder. After updating Obexis, click the extension's ↻ reload button.") {
                    HStack {
                        Button("Show Folder in Finder") {
                            if let folder = store.extensionFolder {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                        }
                        Button("Copy Path") {
                            if let folder = store.extensionFolder { copy(folder.path) }
                        }
                    }
                }
                if let folder = store.extensionFolder {
                    Text(folder.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .padding(.leading, 30)
                }
                step(4, "Optional: in the extension's **Details**, allow it in Incognito to see private windows.")
                Text("Only tabs you add to a group are watched. While Obexis is closed, the extension sleeps. Its toolbar button has an Off switch.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Circle()
                    .fill(store.isConnected ? .green : .orange)
                    .frame(width: 8, height: 8)
                Text(store.isConnected ? "Connected — you're all set." : "Waiting for the extension to connect…")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey, @ViewBuilder accessory: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.callout.weight(.semibold).monospacedDigit())
                .frame(width: 20, height: 20)
                .background(Circle().fill(.quaternary))
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                accessory()
            }
        }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// Shown when a newer release is on GitHub; installs it on request.
struct UpdateBanner: View {
    @Environment(Updater.self) private var updater

    var body: some View {
        if let release = updater.availableRelease {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                        .foregroundStyle(.tint)
                    Text("Obexis \(release.version) is available")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                }
                switch updater.status {
                case .available:
                    HStack(spacing: 8) {
                        Button("Install") { Task { await updater.installAvailableUpdate() } }
                            .buttonStyle(.borderedProminent)
                        Button("Later") { updater.dismissAvailableUpdate() }
                        if let page = release.pageURL {
                            Link("What's new", destination: page)
                                .font(.caption)
                        }
                    }
                    .controlSize(.small)
                case .downloading:
                    progress("Downloading…")
                case .verifying:
                    progress("Checking the signature…")
                case .installing:
                    progress("Opening the installer…")
                default:
                    EmptyView()
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(.tint.opacity(0.1)))
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text).font(.caption).foregroundStyle(.secondary)
        }
    }
}
