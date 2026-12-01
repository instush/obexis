import AppKit
import Foundation
import Observation

/// Checks the GitHub repository's latest release, downloads its installer,
/// makes sure it's signed with our Developer ID team and notarized by Apple,
/// then opens it in Installer (which quits and reopens Obexis).
@MainActor
@Observable
final class Updater {
    struct Release: Equatable, Sendable {
        var version: String
        var notes: String
        var downloadURL: URL
        var fileName: String
        var pageURL: URL?
    }

    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Release)
        case verifying(Release)
        case installing(Release)
        case failed(String)
    }

    private(set) var status: Status = .idle
    private(set) var lastChecked: Date?
    /// Set for checks the user asked for, so the UI can answer even "no update".
    var userAlert: String?

    var checksAutomatically = UserDefaults.standard.object(forKey: "checkForUpdates") == nil || UserDefaults.standard.bool(forKey: "checkForUpdates") {
        didSet { UserDefaults.standard.set(checksAutomatically, forKey: "checkForUpdates") }
    }

    /// "owner/name" from Info.plist (ObexisUpdateRepository).
    let repository: String?
    /// The Developer ID team an update must be signed by (ObexisUpdateTeamID).
    let teamID: String?
    let currentVersion: String

    var isConfigured: Bool { repository != nil && teamID != nil }

    var availableRelease: Release? {
        switch status {
        case .available(let r), .downloading(let r), .verifying(let r), .installing(let r): r
        default: nil
        }
    }

    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let environment = ProcessInfo.processInfo.environment

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        repository = environment["OBEXIS_UPDATE_REPO"] ?? info["ObexisUpdateRepository"] as? String
        teamID = environment["OBEXIS_UPDATE_TEAM"] ?? info["ObexisUpdateTeamID"] as? String
        currentVersion = environment["OBEXIS_FAKE_VERSION"] ?? info["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Checks shortly after launch and then every 12 hours, if enabled.
    func start() {
        if environment["OBEXIS_UPDATE_TEST"] != nil {
            Task { await runSelfTest() }
            return
        }
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                if let self, self.checksAutomatically, self.isConfigured { await self.check(userInitiated: false) }
                try? await Task.sleep(for: .seconds(12 * 60 * 60))
            }
        }
    }

    // MARK: - Checking

    func check(userInitiated: Bool) async {
        guard let repository else {
            if userInitiated { userAlert = "This build of Obexis doesn't know where to look for updates." }
            return
        }
        switch status {
        case .checking, .downloading, .verifying, .installing: return
        default: break
        }
        status = .checking
        do {
            let release = try await Self.latestRelease(in: repository)
            lastChecked = .now
            if Self.isVersion(release.version, newerThan: currentVersion) {
                status = .available(release)
                if userInitiated { userAlert = nil }
            } else {
                status = .upToDate
                if userInitiated { userAlert = "You're up to date. Obexis \(currentVersion) is the latest version." }
            }
        } catch {
            status = .failed(error.localizedDescription)
            if userInitiated { userAlert = "Couldn't check for updates: \(error.localizedDescription)" }
        }
    }

    func dismissAvailableUpdate() {
        if case .available = status { status = .idle }
    }

    // MARK: - Installing

    func installAvailableUpdate() async {
        guard case .available(let release) = status, let teamID else { return }
        status = .downloading(release)
        do {
            let file = try await Self.download(release)
            status = .verifying(release)
            try await Self.verify(file, teamID: teamID)
            status = .installing(release)
            // The package's scripts quit this app and reopen the new one.
            NSWorkspace.shared.open(file)
        } catch {
            status = .failed(error.localizedDescription)
            userAlert = "The update couldn't be installed: \(error.localizedDescription)"
        }
    }

    // MARK: - GitHub

    private struct GitHubRelease: Decodable {
        struct Asset: Decodable {
            var name: String
            var browser_download_url: URL
        }
        var tag_name: String
        var body: String?
        var html_url: URL?
        var draft: Bool?
        var prerelease: Bool?
        var assets: [Asset]
    }

    struct UpdateError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    nonisolated private static func latestRelease(in repository: String) async throws -> Release {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            throw UpdateError(message: "Bad repository name \(repository).")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Obexis-Updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw UpdateError(message: code == 404 ? "No release has been published yet." : "GitHub answered with status \(code).")
        }
        let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard let asset = release.assets.first(where: { $0.name.hasSuffix(".pkg") }) else {
            throw UpdateError(message: "The latest release has no installer attached.")
        }
        let version = release.tag_name.hasPrefix("v") ? String(release.tag_name.dropFirst()) : release.tag_name
        return Release(version: version, notes: release.body ?? "", downloadURL: asset.browser_download_url,
                       fileName: asset.name, pageURL: release.html_url)
    }

    nonisolated private static func download(_ release: Release) async throws -> URL {
        var request = URLRequest(url: release.downloadURL, timeoutInterval: 120)
        request.setValue("Obexis-Updater", forHTTPHeaderField: "User-Agent")
        let (temporary, response) = try await URLSession.shared.download(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError(message: "The download failed (status \((response as? HTTPURLResponse)?.statusCode ?? 0)).")
        }
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Obexis/Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(release.fileName)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    /// The package must be signed by our Developer ID Installer certificate
    /// and accepted by Gatekeeper as notarized; otherwise it isn't opened.
    nonisolated private static func verify(_ file: URL, teamID: String) async throws {
        let signature = try run("/usr/sbin/pkgutil", ["--check-signature", file.path])
        guard signature.contains("signed by a developer certificate issued by Apple for distribution"),
              signature.contains("Developer ID Installer:"),
              signature.contains("(\(teamID))")
        else {
            throw UpdateError(message: "The downloaded installer isn't signed by the expected developer (\(teamID)).")
        }
        let assessment = try run("/usr/sbin/spctl", ["--assess", "--type", "install", "-vv", file.path])
        guard assessment.contains(": accepted"), assessment.contains("Notarized Developer ID") else {
            throw UpdateError(message: "macOS didn't accept the downloaded installer as notarized.")
        }
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }

    nonisolated static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        func parts(_ v: String) -> [Int] { v.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let a = parts(candidate), b = parts(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: - Testing (OBEXIS_UPDATE_TEST=1)

    /// Checks, downloads and verifies without installing, prints each step, and quits.
    private func runSelfTest() async {
        func say(_ line: String) { FileHandle.standardError.write(Data(("[update-test] " + line + "\n").utf8)) }
        say("repository \(repository ?? "-"), team \(teamID ?? "-"), running \(currentVersion)")
        say("0.10.0 > 0.9.1: \(Self.isVersion("0.10.0", newerThan: "0.9.1")), 0.2.0 > 0.2.0: \(Self.isVersion("0.2.0", newerThan: "0.2.0")), 1.0 > 0.9.9: \(Self.isVersion("1.0", newerThan: "0.9.9"))")
        await check(userInitiated: true)
        say("check: \(status) \(userAlert ?? "")")
        if case .available(let release) = status, let teamID {
            do {
                let file = try await Self.download(release)
                say("downloaded \(file.lastPathComponent) (\((try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) ?? "?") bytes)")
                try await Self.verify(file, teamID: teamID)
                say("verified: signed by team \(teamID) and notarized")
                do {
                    try await Self.verify(file, teamID: "WRONGTEAM1")
                    say("ERROR: a wrong team was accepted")
                } catch {
                    say("wrong team correctly refused: \(error.localizedDescription)")
                }
            } catch {
                say("failed: \(error.localizedDescription)")
            }
        }
        NSApp.terminate(nil)
    }
}
