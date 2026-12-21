# AGENTS.md — FocusBar project guidance

This is the canonical project instruction file for OpenCode and other agents.
`CLAUDE.md` is a symlink to this file for Claude Code compatibility.
`PLAN.md` is the milestone and verification history; `docs/ROADMAP.md` is the
task-level factory roadmap; `README.md` is user-facing documentation. Read the
relevant docs when the task needs product, architecture, security, or release
context.

## Project

Native macOS 14+ menu-bar productivity app (`MenuBarExtra` with `.window` style, `LSUIElement`). Swift/SwiftUI, local-first, no accounts, servers, analytics, telemetry, or app-initiated network calls. Optional multi-Mac sync writes to a user-selected folder only.

## Build system

- `project.yml` is the source of truth. `FocusBar.xcodeproj` is generated with XcodeGen 2.46+.
- **Never hand-edit `project.pbxproj`.** Add/remove files or settings in `project.yml`, then run `xcodegen generate`.
- The only approved third-party dependency is `KeyboardShortcuts` (SPM, currently 1.17.x). Do not add others without explicit user approval.
- Deployment target: macOS 14.0. Swift 5 language mode.
- `FocusBarBrowserBridge` is an unprivileged command-line target embedded at `Contents/MacOS/` and launched by Zen/Firefox for the FocusBar extension. `FocusBarFirefoxExtension/` is the extension source, bundled into the app's Resources as a folder.
- The embedded `FocusBarHelper` LaunchDaemon is signed with the app and registered through `SMAppService`. The app must be signed with a stable Apple Development/Developer ID identity and live in `/Applications` when exercising M6. `CODE_SIGNING_ALLOWED=NO` is fine for the unit-test suite but cannot produce a usable daemon. The default ad-hoc Xcode Debug build cannot satisfy the helper's code-signing check; the UI explains this. Never weaken the helper's client requirement to accommodate ad-hoc builds.

## Commands

```sh
xcodegen generate
xcodebuild -project FocusBar.xcodeproj -scheme FocusBar -configuration Debug \
  -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project FocusBar.xcodeproj -scheme FocusBar \
  -destination 'platform=macOS' test CODE_SIGNING_ALLOWED=NO

# Zen/Firefox extension logic and packaging script (Node, no packages).
node --test scripts/firefox-extension.test.mjs

# Owner only: sign the extension through addons.mozilla.org (unlisted).
WEB_EXT_API_KEY=… WEB_EXT_API_SECRET=… scripts/sign-firefox-extension.sh

# Signed menu-bar/popover UI smoke test.
xcodebuild -project FocusBar.xcodeproj -scheme FocusBarUITests \
  -destination 'platform=macOS' test \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Automatic \
  CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM=YOUR_TEAM_ID
```

## Factory workflow

FocusBar uses a durable software-factory workflow adapted from the `dak-peak`
setup. Commands run in the current OpenCode session; skills load on demand.
Progress survives across sessions through these files:

- `.factory/STATE.md` — concise current state, verified foundation, blockers.
- `.factory/WORK_LOG.md` — append-only history of completed/blocked tasks.
- `.factory/TASK_TEMPLATE.md` — task definition standard.
- `docs/ROADMAP.md` — `FB-NNN` task roadmap and status vocabulary.
- `docs/FOLLOW_UPS.md` — durable register for gaps and accepted limitations.
- `docs/DECISIONS.md` — decision index (new material decisions get a `D-` entry).
- `docs/QUALITY_AND_TESTING.md`, `docs/SECURITY_AND_PRIVACY.md`,
  `docs/THREAT_MODEL.md`, `docs/DEPENDENCIES.md`, `docs/RELEASE_CHECKLIST.md` —
  the operating rules referenced by the commands.

Commands:

| Command | Purpose |
| --- | --- |
| `/factory-start` | Inspect, initialize, or resume; reconcile state with evidence. |
| `/factory-plan` | Refine the roadmap without coding. |
| `/factory-add-task "…"` | Capture a future `BACKLOG` task without implementation. |
| `/factory-next [FB-ID]` | Implement exactly one dependency-ready task. |
| `/factory-status` | Read-only progress report. |
| `/factory-test [scope]` | Run the right tests/diagnostics. |
| `/factory-review [scope]` | Review the current diff and fix only clear in-scope defects. |
| `/factory-security-audit [scope]` | Security/privacy audit. |
| `/factory-release` | Release gates and GO/NO-GO; never deploys. |
| `/factory-help` | Explain the workflow. |

Factory rules:

- Read `AGENTS.md`, `.factory/STATE.md`, `docs/ROADMAP.md`, and
  `docs/FOLLOW_UPS.md` before editing. Load the relevant skills.
- One task per `/factory-next` call. `BACKLOG` tasks are not eligible until
  `/factory-plan` or the owner promotes them to `TODO`.
- Manual-verification tasks (`FB-002`–`FB-008`) need the owner on a real desktop.
  Never claim a TCC, browser, helper, or two-Mac check passed from unit tests.
- A task is `DONE` only when every acceptance criterion and required
  verification passed, with evidence in the task/state/work log.
- Every remaining issue needs a disposition: an `FB-` task, an `FU-` entry, a
  release-checklist gate, or an accepted limitation in the relevant decision.
- Do not commit, push, tag, deploy, publish, notarize, change signing, register
  or unregister the helper, delete sync folders, or reset user data without
  explicit owner instruction.
- Run `bash scripts/validate-factory.sh` after changing factory files.

## Architecture rules

- Views → `AppModel` / `@Observable` stores → services. No persistence or AppleScript in views.
- `SessionManager` owns the explicit state machine and absolute `endDate` timing. Never use a decrementing in-memory counter as the source of truth. `refresh()` recomputes from the clock and is called on tick, wake, and restore.
- Persistence goes through the `PersistenceController` actor. JSON files use a versioned envelope, atomic writes, and corrupt-file quarantine. Data lives in `~/Library/Application Support/FocusBar/`.
- Optional multi-Mac sync is separate from local persistence: `SyncCoordinator` exports a per-device snapshot to the user-selected folder, imports other devices' snapshots, and applies merged data back through store `replaceWithSynced`/`saveSynced` methods. Before applying, it re-merges the engine's result with the current local state and updates every store before its first suspension point, so edits and deletions made while the folder sync was in flight are never overwritten. Sync must never block local writes, and a missing/unavailable sync folder must leave local data intact.
- Statistics are derived from `[SessionRecord]`; never persist duplicate totals.
- `BlockingEngine` coordinates `Blocker` implementations and the system-wide client. Blocking is best-effort: never claim guaranteed enforcement, never force-terminate, and never silently report blocking as active when permission failed.
- Browser guard (AppleScript): active tab only; Safari, Chrome, and Chromium browsers with Chrome's scripting dictionary (Brave, Edge, Arc, Vivaldi, Helium); hostname-only persistence; generic bundled blocked page. Chromium scripts address apps by bundle identifier. Apple Events work runs off the main thread with timeouts. Zen/Firefox have no tab scripting and use the extension below.
- Zen/Firefox extension: `FocusBarFirefoxExtension` blocks main-frame navigations with `webRequest` and gets the block state from the app through native messaging → `FocusBarBrowserBridge` → a user-only Unix socket (`~/Library/Application Support/FocusBar/browser-bridge.sock`, mode 0600, same-UID peers only) served by `BrowserBridgeServer`/`BrowserExtensionBridge`. It is fail-open: when the app or bridge is unavailable, nothing is blocked. Only hostnames cross back to the app, and the app records a report only if it is a valid hostname that matches the active blocklist. The blocked page returns only to http(s) addresses. No network listener, no localhost HTTP server, no network requests.
- `BrowserExtensionInstaller` writes only `com.kanharithsok.focusbar.json` in `~/Library/Application Support/Mozilla/NativeMessagingHosts`, the one per-user folder Gecko reads on macOS (Zen reads it too and ignores `zen/NativeMessagingHosts`; verified with Zen 1.27.1b), and only after the user clicks **Add to Zen/Firefox…** or **Load temporarily…**. It then opens the bundled `.xpi` with that browser, which shows its own install prompt. It may repair a FocusBar manifest that points at a moved app, never creates one unasked, and never touches other files there (for example Bitwarden's). Bridge code is excluded from the privileged helper target.
- Extension packages: the "Package Zen/Firefox extension" build phase (`scripts/bundle-firefox-extension.sh`) always bundles an unsigned `FocusBarBrowserGuard.xpi` and bundles `signed-extension/focusbar-browser-guard.xpi` as `FocusBarBrowserGuard-signed.xpi` only when its files match `FocusBarFirefoxExtension/` byte for byte. Prefer the signed package. The unsigned one is offered only to Zen, whose user must set `xpinstall.signatures.required` to false themselves. Never change browser preferences, write `user.js`, or install enterprise policies on the user's behalf, and never commit addons.mozilla.org credentials.
- System-wide website blocking (M6) is opt-in and implemented as a signed `SMAppService` LaunchDaemon (`FocusBarHelper`) plus a marked `/etc/hosts` section. The app side is `SystemBlockingService` / `SystemBlockingClient`; the helper is `HostsBlockingService`.
- Keep the helper's XPC surface minimal and validate callers with a code-signing requirement that pins the team identifier. If the helper has no valid team identifier, it fails closed and refuses every connection; never fall back to a weaker requirement such as `anchor apple generic` alone. Never accept arbitrary paths, shell commands, or unvalidated hostnames.
- The helper only removes/appends its own `# >>> FocusBar managed block >>>` section. Never overwrite unrelated `/etc/hosts` content. Writes must stay atomic and preserve permissions.
- Lease semantics are fail-open: the app heartbeats; the helper removes the block on session end, expiry, reinstall, reboot, or stale helper launch. Never leave a permanent block behind.
- Domain expansion is explicit because `/etc/hosts` has no wildcards. Keep common-subdomain expansion and the UI's best-effort wording honest.
- Do not register the helper automatically, add a Network Extension, write arbitrary system network configuration, or add a second privileged component without explicit user approval.
- The opt-in Mozilla browser restart uses `NSRunningApplication.terminate()` only (a normal quit request) and reopens the browser with `NSWorkspace`. Never force-terminate a browser or delete its profile/cache. It exists only to clear browser-internal DNS/connections for the hosts block, runs only when the marked hosts section actually appears or disappears, and skips browsers whose FocusBar extension is connected. A cached offline page may still need a reload.
- Uninstall/lifecycle edge cases: an app quit/crash/delete leaves the helper's fail-open lease to clear hosts; a helper unregister/SIGTERM cleans immediately; a reboot/helper launch clears stale sections. Deleting the app does **not** auto-unregister the LaunchDaemon; document/use **Remove helper** or System Settings → Login Items & Extensions. Browser caches may outlive hosts cleanup. Do not assume the app can remove a block after it has been deleted.

## Testing

- Unit tests use real persistence pointed at temp directories and an injectable clock; `automaticallyTicks: false` for deterministic session tests.
- Run the full test command above before claiming success. Distinguish automated tests from manual macOS-permission/browser checks.
- Hosts rendering/validation, lease/status logic, settings decoding, and blocking-plan decisions are unit-tested. The privileged daemon, XPC connection, `/etc/hosts` writes, registration approval, and cross-browser behavior require manual verification on a real desktop session.
- Sync merge rules, tombstones, shared-settings timestamps, snapshot round trips, two-device convergence, and local edits during an in-flight sync are unit-tested with temporary folders.
- The browser bridge protocol, socket server, installer, and an end-to-end run of the embedded `FocusBarBrowserBridge` executable are unit-tested with temporary sockets/folders; the extension's matching, redirect, sweep, fail-open, and recovery logic is tested with Node against a fake `browser` API. Loading the extension in a real Zen/Firefox requires manual verification. Real iCloud Drive materialization, TCC folder access, and cross-Mac propagation still require manual verification on two signed-in Macs.
- `FocusBarUITests` is the signed menu-bar/popover smoke test (launch with a temporary data dir, click the status item, assert key controls, attach a screenshot). It covers the layout structure; visual feel and real-app blocking still need desktop checks.
- Browser/app blocking, Apple Events permission, menu-bar visual feel, and the global shortcut panel require manual verification on a real desktop session.

## Data and statistics

- Files: `settings.json`, `sessions.json`, `activeSession.json`, `captures.json`, `intentions.json`, `blockedAttempts.json`, and sync bookkeeping in `syncState.json`.
- The optional shared folder contains only `devices/device-<UUID>.json` snapshots with sessions, captures, intentions, blocked attempts, shared settings, and deletion tombstones. Active sessions and device-specific settings are never written there.
- `StatsCalculator` is the single source for focus minutes/ratings. Never persist totals, streaks, or derived summaries.
- Focus minutes are attributed to the session's start day. Only Hyperfocus contributes; early-ended sessions contribute actual elapsed time.
- Blocked attempts store only bundle IDs or normalized hostnames plus browser/session/timestamp/detail. Never store full URLs, paths, queries, or page content.

## Manual verification still required

Automated tests cannot validate these; do not claim they passed without a real desktop check:
- Menu-bar-only launch and popover layout.
- Safari/Chrome Automation permission and active-tab redirect to `blocked.html`; the same for Brave, Edge, Arc, Vivaldi, and Helium where installed (Arc's scripting is unverified).
- The FocusBar extension in Zen/Firefox: Connect… writes the manifest, the temporary add-on connects, navigations and already-open tabs redirect to the extension's blocked page, attempts are counted, blocking lifts when FocusBar quits or the session ends, and tabs return afterward.
- Real app hide / normal quit-request behavior.
- Global `⌃⌥Space` panel focus and timing.
- Notification permission/display.
- System helper registration/approval, daemon launch as root, XPC code-signing rejection, marked `/etc/hosts` apply/remove, force-quit lease expiry, helper reinstall/reboot cleanup, system-wide blocking in Safari/Chrome/Brave (and Firefox/Arc if installed) plus non-browser clients, and the opt-in Zen/Firefox restart at session start/end.
- Optional two-Mac sync: choose the same iCloud Drive folder on both Macs, verify iCloud Drive is enabled and the folder remains accessible after relaunch, confirm sessions/captures/intentions/settings/blocked attempts arrive, confirm deletions do not reappear, and confirm an active session and the system-helper toggle stay local.

## Product guardrails

- Do not add streaks, leaderboards, achievements, guilt messaging, or gamification.
- Do not shame users for missed sessions or low ratings.
- Keep scope to attention management; no unrelated features.
- System-wide blocking is still best effort. Do not describe hosts blocking as guaranteed, and do not hide VPN/encrypted-DNS/wildcard limitations. Browsers can reuse cached DNS, cached pages, or existing connections; hosts changes do not invalidate browser-internal caches, so hard reload/browser restart guidance is required.
- Local-first: no FocusBar servers, accounts, analytics, telemetry, or app-initiated network calls. Multi-Mac sync is optional and only writes JSON snapshots to a folder the user explicitly selects (for example a folder in iCloud Drive); the folder provider performs any network transfer. Do not add hidden or automatic cloud upload, and keep sync off until the user enables it.
- The Zen/Firefox extension is best effort too: the user can disable or remove it, it runs in private windows only if the user allows it, and release Zen/Firefox keep only Mozilla-signed extensions. Do not describe it as tamper-proof.
- Sync architecture: `SyncCoordinator` wires stores to `FolderSyncEngine`; every device writes only its own `devices/device-<UUID>.json` snapshot, and `SyncMerge` unions records by UUID with timestamp-based last-writer-wins. Captures/intention deletions use tombstones in local `syncState.json`. The active session is never synced. Shared settings sync with a timestamp, but device-specific settings (system helper toggle, Mozilla restart, sync configuration) stay local. Never delete or overwrite another device's sync file, and never sync full URLs, page content, or the active session.
