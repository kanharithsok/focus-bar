# FocusBar — Architecture

`PLAN.md` §2 holds the milestone-era architecture narrative. This document is the day-to-day implementation map and invariant list for agents. `AGENTS.md` holds the binding rules.

## Runtime topology

```
SwiftUI Views
    ↓ @Environment / @Bindable
AppModel (composition root) + @Observable stores and managers
    ↓
Services
    ├─ SessionManager        state machine + absolute endDate timing
    ├─ SettingsStore         AppSettings persistence
    ├─ StatsStore / StatsCalculator
    ├─ CaptureStore / IntentionStore / BlockedAttemptStore
    ├─ BlockingEngine
    │    ├─ AppBlocker       NSWorkspace observations, hide/quit request
    │    ├─ BrowserBlocker   Safari/Chromium active-tab guard via AppleScriptRunner
    │    └─ BrowserExtensionBridge → BrowserBridgeServer   Zen/Firefox block state over a user-only socket
    ├─ BrowserExtensionInstaller  native-messaging manifests (explicit Connect…)
    ├─ MozillaBrowserRestarter    optional Zen/Firefox restart when /etc/hosts flips
    ├─ SystemBlockingService registration/approval state
    ├─ SystemBlockingClient  XPC + heartbeat + lease status
    ├─ SyncCoordinator       scheduling/orchestration
    │    ├─ FolderSyncEngine snapshots + NSFileCoordinator
    │    └─ SyncMerge        UUID union + timestamps + tombstones
    ├─ LoginItemManager      SMAppService.mainApp
    └─ NotificationService   optional local notifications
    ↓
PersistenceController (actor, versioned JSON, atomic writes)
    ↓
~/Library/Application Support/FocusBar/

Optional: user-selected sync folder
    └─ devices/device-<UUID>.json

Privileged: FocusBarHelper (SMAppService LaunchDaemon)
    └─ marked /etc/hosts section, fail-open lease

Unprivileged, launched by Zen/Firefox: FocusBarBrowserBridge
    FocusBar extension ⇄ native messaging (stdin/stdout) ⇄ bridge
    bridge ⇄ ~/Library/Application Support/FocusBar/browser-bridge.sock ⇄ app
```

## Layer rules

- SwiftUI views render state and send intents. They do not read/write files, run AppleScript, or implement session rules.
- `AppModel` is the composition root. Stores/managers are `@Observable`; long-lived services are owned there.
- Services own behavior and persistence. Cross-service coordination belongs in `AppModel` or a coordinator, not in a view.
- `PersistenceController` is the only file-persistence path for app data.
- The helper is a separate target with a minimal XPC surface. It never imports app UI code.
- `FocusBarShared` holds types shared by the app and helper (XPC protocol, hosts rendering/validation, code-signing info, the helper's client requirement) and by the app and browser bridge (`BrowserBridgeProtocol.swift`, `UnixSocket.swift`). The helper target excludes the bridge files. Keep it free of app-only dependencies.

## Session state machine

- States: `idle`, `hyperfocus`, `scatterfocus`, `review` (see `SessionState`/`SessionManager`).
- The source of truth is the absolute `endDate`, never a decrementing in-memory counter.
- `refresh()` recomputes remaining time from the clock on tick, wake, and restore.
- Expired sessions are finalized at their planned end time; a session that ended while the app was closed does not gain time.
- Wake/sleep clock jumps must not extend or shorten a session incorrectly.
- Invalid transitions are rejected explicitly and covered by tests.
- Early-end rules apply to Hyperfocus; Scatterfocus can end immediately without a reason.
- Reviews are offered for sessions that ended within 24 hours; older sessions save without a prompt.
- `automaticallyTicks: false` is used in tests for deterministic timing.

## Persistence

- Files: `settings.json`, `sessions.json`, `activeSession.json`, `captures.json`, `intentions.json`, `blockedAttempts.json`, `syncState.json`.
- Envelope: `{ "schemaVersion": 1, "payload": ... }`.
- Writes are atomic. Corrupt files are quarantined as `filename.corrupt-<timestamp>`; never delete or silently overwrite them.
- Newer schema versions are left untouched and reported.
- Derived totals, streaks, and statistics are never persisted; `StatsCalculator` derives them from records.
- A schema change needs a version bump, a compatibility/migration path, and tests for old, corrupt, and newer files.
- Focus minutes are attributed to the session start day; only Hyperfocus contributes; early-ended sessions contribute actual elapsed time.
- Blocked attempts store only bundle IDs or normalized hostnames plus browser/session/timestamp/detail. Never full URLs, paths, queries, or page content.

## Blocking stack

- `BlockingEngine` coordinates independent `AppBlocker` and `BrowserBlocker` implementations and reports status honestly.
- App blocking uses `NSWorkspace` launch/activation observations. Hide is the default; termination is a normal quit request only. Never force-terminate.
- The AppleScript browser guard covers Safari, Chrome, Brave, Edge, Arc, Vivaldi, and Helium, active tab only. Apple Events run through `AppleScriptRunner` off the main thread with timeouts. Polling happens only while a supported browser is foreground; activation triggers an immediate check.
- Zen/Firefox use the FocusBar extension instead (see below). `BlockingPlan.extensionBlockingEnabled` follows the same website setting, break, and suspension rules as the guard but doesn't need the app's bundled blocked page.
- `BlockingEngine.onConfigurationChanged` fires after every start, stop, suspension change, and settings change. `AppModel` uses it to let `MozillaBrowserRestarter` restart Zen/Firefox only when the hosts section actually flips, skipping browsers with a connected extension.
- Redirect failures never close the tab. Permission denial, timeout, and browser-not-running states are surfaced distinctly.
- The bundled `blocked.html` page is generic and local. It must not include user text.
- `SystemBlockingService` owns registration/approval; `SystemBlockingClient` owns XPC, heartbeat, and live status.
- System-wide blocking is opt-in and disabled by default. It is not a Network Extension and does not guarantee enforcement.

## Zen/Firefox extension bridge

- `FocusBarFirefoxExtension/` (MV2, persistent background, Gecko ID `focusbar@kanharithsok`) blocks `main_frame` requests with `webRequest` and redirects them to its own `blocked.html`. At session start it redirects already-open matching tabs; after the session the blocked page returns to the original http(s) address when the tab is shown. Within three minutes after a session, a failed load of a just-unblocked site is reloaded once with the cache bypassed, which clears Firefox's cached loopback address from the hosts block.
- The extension calls `runtime.connectNative("com.kanharithsok.focusbar")`. The browser launches `FocusBarBrowserBridge` with stdin/stdout framing (4-byte little-endian length + JSON, capped at 256 KB). The bridge connects to the app's socket and relays newline-delimited JSON (`hello`, `blocked`, `state`; see `BrowserBridgeProtocol.swift`). It reports `active: false` whenever the app is unreachable and exits when the browser closes stdin.
- `BrowserBridgeServer` listens only after the user connected Zen/Firefox. The socket is mode 0600, peers must share the user's UID, a socket still served by another FocusBar copy is never taken over, and only a stale socket (never another file type) is removed. `BrowserExtensionBridge` tracks connected browsers for the UI and restarter.
- `BlockingEngine` publishes `state` on every reconfiguration and records `blocked` reports only for valid hostnames that match the active blocklist, de-duplicated per browser and host for 60 seconds.
- `BrowserExtensionInstaller` writes `com.kanharithsok.focusbar.json` (path to the embedded bridge, `allowed_extensions` = the FocusBar ID) into `~/Library/Application Support/Mozilla/NativeMessagingHosts` on **Add to Zen/Firefox…** or **Load temporarily…** when Zen or Firefox is installed. Gecko on macOS reads per-user manifests only from that folder, and Zen 1.27.1b was verified to ignore `zen/NativeMessagingHosts`, so one file serves both, repairs FocusBar manifests that point at a moved app on launch, and on **Disconnect** removes only files that decode as FocusBar's.

- Installing (`D-016`): **Add to Zen/Firefox…** opens a bundled `.xpi` with that browser through `NSWorkspace`; the browser shows its own install prompt. The "Package Zen/Firefox extension" build phase (`scripts/bundle-firefox-extension.sh`) zips `FocusBarFirefoxExtension/` into `FocusBarBrowserGuard.xpi` and copies `signed-extension/focusbar-browser-guard.xpi` to `FocusBarBrowserGuard-signed.xpi` only when its files match the source byte for byte. The installer prefers the signed package and offers the unsigned one only to Zen (`GeckoBrowser.acceptsUnsignedPackages`). `extensionNeedsUpdate` compares the connected extension's version (from its hello) with the bundled `manifest.json`.

## Privileged helper

- Registered through `SMAppService` only after an explicit user action in Settings.
- Must be signed by the same team as the app; the app should live in `/Applications` for registration. Ad-hoc Debug builds cannot use it, and the UI must explain that rather than weakening the helper.
- XPC caller validation uses a code-signing requirement pinned to the team identifier; reject anything that does not match. Without a valid team identifier the helper refuses every connection (fail closed) while still clearing stale hosts sections.
- Validate every hostname; reject malformed, empty, overlong, or non-host input. No arbitrary paths, shell commands, or unvalidated values cross the boundary.
- Only remove/append the `# >>> FocusBar managed block >>>` section. Preserve unrelated content and file permissions. Refuse malformed markers rather than overwriting the file.
- Writes are atomic. DNS is flushed after apply/remove.
- Lease is fail-open: 30 seconds, heartbeat every 8 seconds. Cleanup happens on session end, lease expiry, helper reinstall, SIGTERM/unregister, and reboot/stale launch.
- Deleting the app does not auto-unregister the daemon; the user must use **Remove helper** or System Settings. Browser caches may outlive cleanup.

## Sync

- Separate from local persistence and off by default.
- Each device writes only `devices/device-<UUID>.json`; never another device's file.
- Snapshots contain sessions, captures, intentions, skipped days, blocked attempts, shared settings, and deletion tombstones.
- The active session and device-specific settings (helper toggle, Zen/Firefox restart, start-at-login, notification permission, sync configuration) are never synced.
- `SyncMerge` unions records by UUID; sessions use `updatedAt`; captures/intentions/attempts use creation timestamps with a deterministic tie-break. Shared settings use a timestamped last-writer-wins snapshot.
- Capture/intention deletions are tombstoned locally and included in snapshots so deleted records do not reappear from an older remote snapshot.
- File operations use `NSFileCoordinator` and atomic writes. Unreadable or newer-schema remote files are skipped with a warning; a newer-schema local snapshot stops export rather than overwriting.
- The engine merges a snapshot taken before it read the folder. Before applying, `SyncCoordinator` merges that result once more with the current local state and replaces every store's in-memory data before the first suspension point, then saves. Sessions, captures, attempts, and deletions recorded during the folder exchange are kept; tests inject edits through a `SyncEngine` stand-in.
- A missing/unavailable sync folder must leave local data intact and local use unblocked.
- No network code. The folder provider performs any transfer.

## Threading and failure behavior

- UI state is main-actor bound. Persistence and helper I/O are asynchronous.
- Apple Events and file coordination must not block the main thread.
- Timer ticks are cheap and only active when needed; no busy polling while idle.
- Fail open for blocking: a crash, missing permission, unavailable helper, or unreadable sync folder must not leave a permanent system block or break local use.
- Errors are surfaced with actionable messages; never claim success when a permission, helper, or file operation failed.

## Where to change what

| Change | Primary files |
| --- | --- |
| Session rules/timing | `FocusBar/Services/SessionManager.swift`, models, `SessionManagerTests` |
| Persistence/schema | `PersistenceController.swift`, models, `PersistenceTests` |
| App/browser blocking | `FocusBar/Services/Blocking/*`, `BlockingTests`, `HostnameMatcherTests` |
| Zen/Firefox extension | `FocusBarFirefoxExtension/*`, `scripts/firefox-extension.test.mjs`, `scripts/package-firefox-extension.sh` |
| Browser bridge | `FocusBarBrowserBridge/main.swift`, `FocusBarShared/BrowserBridgeProtocol.swift`, `FocusBarShared/UnixSocket.swift`, `BrowserBridgeServer`, `BrowserExtensionBridge`, `BrowserExtensionInstaller`, `BrowserBridgeTests` |
| System helper/hosts | `FocusBarHelper/*`, `FocusBarShared/HostsBlocking.swift`, `SystemBlocking*`, helper tests |
| Sync | `FocusBar/Services/Sync/*`, `SyncModels.swift`, `SyncTests` |
| Settings/UI | `FocusBar/Views/*`, `AppModel.swift`, `SettingsStore` |
| Project settings | `project.yml`, then `xcodegen generate` |

Never hand-edit `project.pbxproj`. Add files/settings in `project.yml`.
