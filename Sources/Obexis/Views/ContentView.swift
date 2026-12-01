import SwiftUI

struct ContentView: View {
    @Environment(AppStore.self) private var store
    @Environment(Updater.self) private var updater
    @AppStorage("keepOnTop") private var keepOnTop = false

    var body: some View {
        @Bindable var store = store
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            Group {
                switch store.selection {
                case .group(let id) where store.group(id) != nil:
                    GroupView(groupID: id)
                        .id(id)
                default:
                    TabBrowserView(mode: .browse)
                }
            }
        }
        .background(WindowLevelSetter(floating: keepOnTop))
        .alert("Software Update", isPresented: Binding(get: { updater.userAlert != nil }, set: { if !$0 { updater.userAlert = nil } })) {
            Button("OK", role: .cancel) { updater.userAlert = nil }
        } message: {
            Text(updater.userAlert ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $keepOnTop) {
                    Label("Keep on Top", systemImage: keepOnTop ? "pin.fill" : "pin")
                }
                .help(keepOnTop ? "Stop keeping Obexis in front of other windows" : "Keep Obexis in front of all other windows")
            }
        }
    }
}

/// Floats the hosting window above other apps' windows when `floating` is on.
private struct WindowLevelSetter: NSViewRepresentable {
    let floating: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let level: NSWindow.Level = floating ? .floating : .normal
        DispatchQueue.main.async { view.window?.level = level }
    }
}

/// A small favicon with a fallback glyph. Chrome hands us http(s) and data: URLs.
struct Favicon: View {
    let urlString: String?
    var fallback = "globe"
    var size: CGFloat = 14

    var body: some View {
        Group {
            if let urlString, let url = URL(string: urlString),
               ["http", "https", "data"].contains(url.scheme ?? "") {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().interpolation(.high)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
    }

    private var placeholder: some View {
        Image(systemName: fallback)
            .resizable()
            .scaledToFit()
            .foregroundStyle(.secondary)
            .padding(1)
    }
}

extension String {
    /// Host without a leading "www.", used to filter and label pages.
    var pageDomain: String {
        guard let components = URLComponents(string: self), let scheme = components.scheme else { return "" }
        guard scheme == "http" || scheme == "https", let host = components.host else { return scheme }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
