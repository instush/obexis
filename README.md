# Obexis

A native macOS app for digging into Chrome's network traffic, Wireshark style, scoped to the tabs you care about.

- **Tabs & Windows**: every Chrome window, tab and popup, filterable by domain (type, or click a domain chip). Tick tabs, or a whole window, and press **New Group…**.
- **Groups**: one column per tab, popup or window, each listing its HTTP requests by name the way Chrome DevTools does. Click a request to see its headers, payload and timing. Tabs and popups opened from a member after it joined (for example OAuth popups) are added automatically, from their very first request. You can turn this off in Group Options.
- **Background requests**: service-worker and extension traffic that has no tab can be added as its own column.
- **Keep on Top**: the pin in the toolbar (⌥⌘T) keeps the window in front of other apps.

## How it works

```
Chrome ── Obexis Bridge extension ──WebSocket 127.0.0.1:47823──▶ Obexis.app
          (chrome.tabs, chrome.windows,                          (SwiftUI)
           chrome.webRequest)
```

Chrome 136+ doesn't allow remote debugging of your normal profile, so Obexis reads traffic through a small MV3 extension. The app listens on the loopback interface only and accepts only `chrome-extension://` origins, so websites can't connect to it. Nothing leaves your Mac.

### Keeping the browser light

- **Only grouped tabs are watched.** The app tells the extension which tabs and windows are in groups. The extension registers its `webRequest` listeners with Chrome filtered to exactly those tabs, so Chrome never calls it for any other tab. A tab's capture starts when it joins a group; use **Reload Tab** in its column to capture the page from the start.
- **Record** (sidebar switch, ⌘E): off removes every listener.
- **Full details** (sidebar switch, ⇧⌘D):
  - *On*: URL, method, status, all request and response headers (including cookies), request body, remote IP, cache, timing, redirects and errors. That's everything Chrome exposes to extensions; response bodies aren't available to extensions.
  - *Off*: Chrome isn't asked for headers or request bodies at all. You get the General section (URL, method, status, remote IP, type, initiator) and Timing; the Payload tab stays empty.
- **Payloads are decoded only when you open them.** Base64, gzip/zlib and JSON are detected in the Payload tab; binary data gets a hex preview.
- **The extension sleeps while Obexis is closed.** It removes all listeners and checks for the app once a minute, when a Chrome window gains or loses focus, and for a few seconds after either. Its toolbar popup has an **Active** switch; off stops even that. The toolbar badge shows **REC** while it's capturing.

## Build

Requires Xcode 16+ (Swift 6) on macOS 14+.

```bash
scripts/build-app.sh          # -> build/Obexis.app and build/Obexis.zip (universal)
open build/Obexis.app
```

For development, `swift run` works too, and you can open `Package.swift` in Xcode. Run `swift scripts/make-icons.swift` to re-render the icons. Set `OBEXIS_DEBUG=1` to log bridge traffic to stderr. For layout checks, `OBEXIS_SNAPSHOT_DIR=<folder>` (with optional `OBEXIS_SNAPSHOT_SIZES=1200x800,1000x612`) resizes the window, saves a PNG per size and quits; `OBEXIS_HOME` and `OBEXIS_PORT` run a test copy beside your real one.

## Connect Chrome (once per Mac)

1. Launch Obexis. It copies the extension to `~/Library/Application Support/Obexis/ChromeExtension`.
2. In Chrome, open `chrome://extensions` and turn on **Developer mode**.
3. Click **Load unpacked** and choose that folder. **Set Up…** in the app's sidebar has buttons to reveal or copy the path. After that, updates are automatic: the build stamps the extension with a fingerprint of its files, Obexis copies them into place when it launches, and the extension reloads itself when it sees newer files. If that can't work (the extension was loaded from another folder, or it's older than 0.2.0), the sidebar asks you to click ↻ in chrome://extensions.
4. Optional: in the extension's Details, allow it in Incognito.

The sidebar dot turns green when Chrome is connected.

## Install on another Mac

Download the latest `Obexis-<version>.pkg` from the repository's Releases page (or copy one you built) and double-click it. It's signed and notarized, so it installs without a security warning; Obexis opens when it finishes. Then do **Connect Chrome** above, once per Mac.

## Updates

Obexis checks this repository's latest GitHub Release when it starts and every 12 hours (app menu → **Check for Updates…**; the automatic check can be turned off there too). When there's a newer version, the sidebar shows **Install**: Obexis downloads the installer, refuses it unless it's signed with the expected Developer ID team and notarized by Apple, then opens it. The installer quits Obexis, replaces it, and reopens it; the Chrome extension then reloads itself.

### Publishing a release

1. Raise `CFBundleShortVersionString` in `Resources/Info.plist` and commit.
2. Run:
   ```bash
   scripts/release.sh "What changed"
   ```
   It builds a universal app, signs it, notarizes the installer, tags the commit, pushes, and creates the GitHub Release with the `.pkg` attached.

Repository and signing team are set in `Resources/Info.plist` (`ObexisUpdateRepository`, `ObexisUpdateTeamID`).

### One-time signing setup (Developer ID + notarization)

1. In **Xcode → Settings → Accounts**, select your team and choose **Manage Certificates…**. Click **+** and add a **Developer ID Application** certificate, then **Developer ID Installer** (or create them at developer.apple.com → Certificates).
2. Create an app-specific password at [account.apple.com](https://account.apple.com) (Sign-In and Security → App-Specific Passwords) and save it for notarization:
   ```bash
   xcrun notarytool store-credentials obexis-notary --apple-id YOUR_APPLE_ID --team-id YOUR_TEAM_ID
   ```

`scripts/build-pkg.sh` alone builds an installer: signed when the certificates are in the keychain, and notarized when `NOTARY_PROFILE` is set.
