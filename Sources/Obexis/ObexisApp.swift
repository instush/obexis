import AppKit
import SwiftUI

@main
struct ObexisApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store = AppStore()
    @State private var updater = Updater()
    @AppStorage("keepOnTop") private var keepOnTop = false

    var body: some Scene {
        WindowGroup("Obexis", id: "main") {
            ContentView()
                .environment(store)
                .environment(updater)
                .onAppear { updater.start() }
                // Top-aligned: if content ever needs more height than the window has,
                // it's cut off at the bottom instead of sliding under the toolbar.
                .frame(minWidth: 900, maxWidth: .infinity, minHeight: 560, maxHeight: .infinity, alignment: .top)
        }
        .defaultSize(width: 1280, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task { await updater.check(userInitiated: true) }
                }
                .disabled(!updater.isConfigured)
                Toggle("Check for Updates Automatically", isOn: $updater.checksAutomatically)
                    .disabled(!updater.isConfigured)
            }
            CommandGroup(after: .newItem) {
                Button("New Group") {
                    store.createGroup(named: "", with: [])
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandMenu("Capture") {
                Toggle("Record Traffic", isOn: $store.isRecording)
                    .keyboardShortcut("e", modifiers: .command)
                Toggle("Capture Full Details", isOn: $store.captureFullDetails)
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Refresh Chrome Tabs") { store.refreshTabs() }
                    .keyboardShortcut("r", modifiers: .command)
            }
            CommandGroup(after: .windowArrangement) {
                Toggle("Keep on Top", isOn: $keepOnTop)
                    .keyboardShortcut("t", modifiers: [.command, .option])
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run`) rather than a bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if let folder = ProcessInfo.processInfo.environment["OBEXIS_SNAPSHOT_DIR"] {
            Task { @MainActor in await Self.snapshotWindow(into: URL(fileURLWithPath: folder)) }
        }
    }

    /// Layout testing aid (OBEXIS_SNAPSHOT_DIR): resizes the main window to a
    /// few heights and saves a picture of the whole window, toolbar included.
    @MainActor
    private static func snapshotWindow(into folder: URL) async {
        try? await Task.sleep(for: .seconds(2))
        guard let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) else { return }
        let sizes = (ProcessInfo.processInfo.environment["OBEXIS_SNAPSHOT_SIZES"] ?? "1200x800,1200x640,1000x560")
            .split(separator: ",").compactMap { spec -> NSSize? in
                let parts = spec.split(separator: "x").compactMap { Double($0) }
                return parts.count == 2 ? NSSize(width: parts[0], height: parts[1]) : nil
            }
        for size in sizes {
            var frame = window.frame
            frame.origin.y += frame.height - size.height
            frame.size = size
            window.setFrame(frame, display: true)
            try? await Task.sleep(for: .milliseconds(900))
            guard let view = window.contentView?.superview,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let actual = window.frame.size
            let content = window.contentView
            FileHandle.standardError.write(Data("snapshot \(Int(actual.width))x\(Int(actual.height)) minSize \(window.minSize) contentMinSize \(window.contentMinSize) fullSize \(window.styleMask.contains(.fullSizeContentView)) safeTop \(content?.safeAreaInsets.top ?? -1) fitting \(content?.fittingSize ?? .zero)\n".utf8))
            let url = folder.appendingPathComponent("window-\(Int(actual.width))x\(Int(actual.height)).png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        NSApp.terminate(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
