# FocusBar — Factory Roadmap

This is the task-level execution roadmap for the FocusBar software factory. `PLAN.md` remains the milestone and verification history; `AGENTS.md` remains the binding rule set. Do not rewrite `PLAN.md` history to match this file.

- Current status (2026-12-21): FocusBar v1.0.1 with M1–M8 implemented. M8 (`FB-011`–`FB-015`) added the Zen/Firefox extension and browser bridge, Chromium browsers in the tab guard, a restart-workaround fix, a fail-closed helper requirement, and a sync race fix. Debug build PASS, 139 unit tests and 14 extension tests with 0 failures. Signed UI smoke NOT RUN (no code-signing identity available).
- Active task: None.
- Next action: owner desktop checks for `FB-014`/`FB-015`/`FB-017` (real browsers) and `FB-012` (signed helper), then `FB-016` (Mozilla signing). Other manual gates still require the owner on a real desktop.
- Blockers: No code blocker. The signed UI smoke and manual TCC/helper/browser/two-Mac checks need a signed build and/or the owner on a real desktop; see `FU-021` and `FB-002`–`FB-008`.

## Status vocabulary

| Status | Meaning |
| --- | --- |
| `TODO` | Dependency-ready and eligible for `/factory-next`. |
| `IN_PROGRESS` | Started, not yet verified. |
| `BLOCKED` | Cannot proceed without a decision, permission, hardware, or dependency. Record the exact blocker. |
| `BACKLOG` | Captured, not scheduled; not eligible for `/factory-next` until promoted. |
| `DONE` | Every acceptance criterion and required verification passed, with evidence recorded. |
| `MANUAL` | A manual check recorded outside the task status; never claim it passed without a desktop session. |

## Critical path

`FB-001` is complete and establishes the current build/test evidence. Manual gates (`FB-002`–`FB-008`) run before a public release. `FB-009`/`FB-010` are quality/security hardening tasks that can run in parallel with owner-driven manual checks.

## Task queue

### FB-001 — Verify the factory baseline

- Status: DONE
- Priority: P1
- Type: verification
- Dependencies: None
- Owner: OpenCode engineering agent

**Problem / outcome**

The factory was adopted without rebuilding or retesting the app. Establish a trustworthy, current baseline before any feature or release work.

**Scope**

- Run `bash scripts/validate-factory.sh`.
- Confirm the working tree contains only factory/documentation changes (or report the difference).
- Run the Debug build and unit-test suite with `CODE_SIGNING_ALLOWED=NO` exactly as documented in `AGENTS.md`.
- Run the signed `FocusBarUITests` menu-bar smoke test only if a valid Apple Development identity/team is available; otherwise record `NOT RUN` with the reason.
- Record exact commands, environment facts, results, and any failures in `.factory/STATE.md` and `.factory/WORK_LOG.md`.
- Update `docs/FOLLOW_UPS.md`/`docs/ROADMAP.md` if a new gap or blocker is discovered.

**Out of scope**

- Fixing pre-existing product bugs (capture them as new `FB-`/`FU-` entries).
- Manual desktop/permission checks.
- Changing signing, `project.yml`, dependencies, product code, or tests.
- Committing, pushing, tagging, or releasing.

**Acceptance criteria**

- [x] Factory validation PASS, with output captured.
- [x] Debug build result recorded as PASS/FAIL/BLOCKED/NOT RUN with the exact command.
- [x] Unit-test result recorded with test count and failures.
- [x] Signed UI smoke result recorded as PASS/BLOCKED/NOT RUN with the reason.
- [x] No application source, project, dependency, or test changed by this task.
- [x] `.factory/STATE.md` and `.factory/WORK_LOG.md` updated with real evidence.

**Security / privacy / permissions**

No new permissions or data access. Do not print signing identities, team IDs, user data, or absolute home-directory paths in committed logs.

**Performance / accessibility**

Not applicable; this is a verification task.

**Test plan**

```sh
bash scripts/validate-factory.sh
xcodebuild -project FocusBar.xcodeproj -scheme FocusBar -configuration Debug \
  -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project FocusBar.xcodeproj -scheme FocusBar \
  -destination 'platform=macOS' test CODE_SIGNING_ALLOWED=NO
# Optional signed smoke test when a valid identity/team is configured:
xcodebuild -project FocusBar.xcodeproj -scheme FocusBarUITests \
  -destination 'platform=macOS' test \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Automatic \
  CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM=<team>
```

**Evidence**

- Factory validation: **PASS** — 2026-11-25, `bash scripts/validate-factory.sh`; full output captured locally, not committed.
- Debug build: **PASS** — 2026-11-25, `xcodebuild -project FocusBar.xcodeproj -scheme FocusBar -configuration Debug -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO`; `** BUILD SUCCEEDED **`. One benign Xcode AppIntents metadata warning (no AppIntents dependency); no Swift compiler warnings.
- Unit tests: **PASS** — 2026-11-25, `xcodebuild -project FocusBar.xcodeproj -scheme FocusBar -destination 'platform=macOS' test CODE_SIGNING_ALLOWED=NO`; **105 tests, 0 failures**; `** TEST SUCCEEDED **`.
- Signed UI smoke: **NOT RUN** — `security find-identity -v -p codesigning` reported 0 code-signing identities in this environment, so the signed `FocusBarUITests` scheme could not be exercised. Tracked as `FU-021`.
- Working tree: clean before and after; `git diff --check` PASS; no application source, project, dependency, or test changes.
- Environment: macOS 27.2 arm64, Xcode 27.2 (27B52), Swift 6.4.2 compiler with Swift 5 language mode, XcodeGen 2.48.0, deployment target macOS 14.0.

No new gap was found in the automated baseline. `FU-021` covers the missing signed UI evidence.

## Manual verification gates

These tasks require a real macOS desktop session and, for permission/helper checks, a signed build and possibly a second Mac. They are `BACKLOG` so `/factory-next` does not attempt them without the owner present. `FB-001` is now `DONE`, so their dependency is satisfied; promote one to `TODO` only when the owner is available to perform or observe the check.

### FB-002 — Verify app hide and normal quit requests

- Status: BACKLOG
- Priority: P2
- Type: manual-verification
- Dependencies: FB-001
- Owner: Product owner with agent support

**Scope:** With selected test apps, start a Hyperfocus session and verify hide-by-default; enable the normal quit-request option and verify a cooperative app quits; verify an app that refuses is not force-terminated and the UI reports honestly.

**Out of scope:** Force-killing apps, changing blocking behavior, adding app-specific exceptions.

**Acceptance criteria**

- [ ] Hide behavior works on launch/activation during a session.
- [ ] Normal quit request works where the app honors it.
- [ ] Refusal is reported honestly; no force termination or data loss.
- [ ] Blocking stops or reports accordingly when the session ends.

**Evidence:** Record date, macOS version, app names/versions, and observed behavior (no personal data).

### FB-003 — Verify the global capture shortcut and panel focus

- Status: BACKLOG
- Priority: P2
- Type: manual-verification
- Dependencies: FB-001
- Owner: Product owner with agent support

**Scope:** With FocusBar in the background, press `⌃⌥Space`, type a capture, press Return; verify the panel takes focus, saves once, and dismisses. Verify Escape cancels, a custom shortcut works, and the panel does not steal focus unexpectedly.

**Acceptance criteria**

- [ ] Default shortcut opens the panel from another app.
- [ ] Return saves exactly one capture and dismisses; Escape cancels.
- [ ] Custom shortcut replaces the default and persists after relaunch.
- [ ] Panel focus/timing feels usable and does not disturb the active app after dismissal.

### FB-004 — Verify notification permission and delivery

- Status: BACKLOG
- Priority: P2
- Type: manual-verification
- Dependencies: FB-001
- Owner: Product owner with agent support

**Scope:** Verify no permission prompt at launch; the first session with notifications enabled requests permission; a granted notification is delivered; denial is handled without crashing or pretending notifications work; the setting can be changed later.

**Acceptance criteria**

- [ ] No permission request at launch.
- [ ] Prompt appears at the documented point of use.
- [ ] Granted path delivers the expected notification.
- [ ] Denied path is honest and non-blocking.
- [ ] Permission state survives relaunch and matches System Settings.

### FB-005 — Verify helper lifecycle, force-quit lease, and reboot cleanup

- Status: BACKLOG
- Priority: P0
- Type: manual-verification
- Dependencies: FB-001
- Owner: Product owner with agent support

**Scope:** Using a properly signed build installed in `/Applications`, register/approve the helper, start a session, confirm the marked hosts section, end the session, and confirm exact restoration. Re-verify mid-session enable/disable and unregister/SIGTERM cleanup. Specifically close the documented gaps: force-quit FocusBar during a session and verify the 30-second lease clears the block; reboot with a stale block and verify cleanup on helper launch.

**Acceptance criteria**

- [ ] Helper registers only after explicit Settings action and reports approval honestly.
- [ ] Marked hosts section applies and removes exactly; unrelated content and permissions are preserved.
- [ ] Mid-session enable/disable updates the section.
- [ ] Force-quit removes the block after lease expiry (no permanent block).
- [ ] Reboot/helper launch removes a stale marked section.
- [ ] Unregister/SIGTERM removes the block immediately.
- [ ] Ad-hoc/unsigned clients are rejected and the UI explains the setup requirement.

**Evidence:** Record signing class (not team ID), macOS version, checksums before/after, and observed timing.

### FB-006 — Verify two-Mac folder sync

- Status: BACKLOG
- Priority: P1
- Type: manual-verification
- Dependencies: FB-001
- Owner: Product owner with two Macs

**Scope:** On two Macs signed into the same Apple Account, choose the same iCloud Drive folder; verify sessions/captures/intentions/blocked attempts/shared settings arrive in both directions; verify a deleted capture/intention does not return; verify the active session and device-specific settings stay local; relaunch both apps and confirm folder access; test an unavailable/offline folder without losing local data.

**Acceptance criteria**

- [ ] Both devices write only their own snapshot file.
- [ ] Records and shared settings converge in both directions.
- [ ] Tombstones prevent deleted records from reappearing.
- [ ] Active session and device-specific settings never sync.
- [ ] Relaunch retains folder access; provider errors leave local use intact.
- [ ] No full URLs, page content, or secrets appear in snapshots.

### FB-007 — Verify system-wide blocking in Firefox/Arc if installed

- Status: BACKLOG
- Priority: P2
- Type: manual-verification
- Dependencies: FB-001, FB-005
- Owner: Product owner

**Scope:** If Firefox and/or Arc are installed, verify selected hostnames are blocked during a session and recover after session end. Record the known cached-DNS/connection behavior and hard-reload/browser-restart caveat. If neither is installed, record `NOT RUN` and close with that evidence.

**Acceptance criteria**

- [ ] New navigation in each installed browser hits the hosts-level block during a session.
- [ ] Access recovers after cleanup (subject to browser cache caveats).
- [ ] Findings are recorded without claiming friendly tab-redirect support.

### FB-008 — Verify Start at login

- Status: BACKLOG
- Priority: P2
- Type: manual-verification
- Dependencies: FB-001
- Owner: Product owner

**Scope:** Toggle **Start at login**, log out and back in, verify FocusBar relaunches as a menu-bar app; toggle off and verify it no longer launches. Confirm the Login Items state matches the setting.

**Acceptance criteria**

- [ ] Enabling registers the main app login item and survives logout/login.
- [ ] Disabling removes it.
- [ ] The setting matches System Settings → Login Items.
- [ ] The privileged helper is not registered or affected by this setting.

## Quality and hardening

### FB-009 — Accessibility and VoiceOver audit

- Status: BACKLOG
- Priority: P2
- Type: hardening
- Dependencies: FB-001
- Owner: OpenCode engineering agent + product owner for VoiceOver

**Scope:** Review the popover, session views, settings, history, and emergency stop for VoiceOver labels/hints, keyboard reachability, focus order, color contrast in light/dark mode, reduced motion, and text truncation at the fixed popover width. Fix clear, in-scope accessibility defects and add a manual verification note.

**Acceptance criteria**

- [ ] Every interactive control has an accessible name and useful hint.
- [ ] Timer/status changes are exposed without overwhelming announcements.
- [ ] Full keyboard navigation works; emergency stop is reachable.
- [ ] Light/dark contrast and non-color status cues are acceptable.
- [ ] Findings and any accepted limitations are recorded.

### FB-010 — Privileged helper security review

- Status: BACKLOG
- Priority: P0
- Type: security
- Dependencies: FB-001, FB-005
- Owner: OpenCode engineering agent

**Scope:** Re-review `FocusBarHelper`, `FocusBarShared/HostsBlocking.swift`, `HelperClientRequirement`, `SystemBlockingClient`, and the LaunchDaemon plist against `docs/THREAT_MODEL.md`. Verify caller code-signing validation, minimal XPC surface, hostname validation/expansion bounds, marker-scoped hosts editing, atomic writes/permission preservation, fail-open lease, and log hygiene. Add regression tests for any uncovered logic; do not weaken controls.

**Acceptance criteria**

- [ ] Every XPC entry point validates caller and input; no arbitrary paths/commands/hostnames.
- [ ] Hosts editing only touches the marked section and refuses malformed markers.
- [ ] Lease/heartbeat/cleanup logic has tests for expiry, stale launch, and removal.
- [ ] Logs contain no user content, secrets, or full URLs.
- [ ] Findings have severity, evidence, and a disposition; no control is weakened to pass a test.

### FB-011 — Keep local edits made during an in-flight sync

- Status: DONE (2026-12-21)
- Priority: P0
- Type: bug (data integrity)
- Dependencies: None
- Owner: Claude Code engineering agent

**Problem:** `SyncCoordinator.syncNow()` snapshotted local data, awaited the folder engine, then replaced every store with the engine's merge and reset tombstones from it. A session finished, capture added, or capture deleted during the await was lost or resurrected.

**Acceptance criteria**

- [x] The engine result is re-merged with the current local state, and every store is replaced in memory before the first suspension point, then saved.
- [x] Tombstones recorded during the sync survive.
- [x] Regression test injects edits mid-sync through a `SyncEngine` stand-in; it fails against the previous logic (3 losses) and passes now.
- [x] Full unit suite passes.

### FB-012 — Fail closed when the helper has no team identifier

- Status: BLOCKED — code and unit tests done; needs a signed build on the owner's desktop
- Priority: P0
- Type: security
- Dependencies: FB-005 (signed helper session)
- Owner: Claude Code engineering agent (code), product owner (signed check)

**Problem:** `HelperClientRequirement` fell back to `identifier … and anchor apple generic` without a team identifier, which accepts any Apple-issued certificate. See `D-013`.

**Acceptance criteria**

- [x] The requirement is built only from a valid ten-character team identifier; otherwise the helper refuses every XPC connection while still clearing stale hosts sections.
- [x] `HelperClientRequirementTests` cover valid, missing, and malformed team identifiers; the helper target builds and `--self-test` passes.
- [ ] Signed manual check: the signed app in `/Applications` still registers, connects, and blocks (fold into `FB-005`).

### FB-013 — Restart Zen/Firefox only when the hosts block changes

- Status: DONE (2026-12-21)
- Priority: P1
- Type: bug
- Dependencies: None
- Owner: Claude Code engineering agent

**Problem:** The opt-in restart ran at the end of every session, so breaks with blocking off, suspended breaks, and presets without websites restarted Zen/Firefox for nothing. Suspension and mid-session setting changes didn't trigger it at all.

**Acceptance criteria**

- [x] `MozillaBrowserRestarter` restarts only when the marked hosts section appears or disappears relative to the state the browsers started with; a block already present at launch is not a change.
- [x] Every `BlockingEngine` reconfiguration (start, stop, suspension, settings) reaches the restarter through `onConfigurationChanged`.
- [x] Browsers with a connected FocusBar extension are skipped.
- [x] `MozillaBrowserRestarterTests` cover these cases. The quit/reopen mechanism itself is unchanged from the manually verified M6 version.

### FB-014 — Chromium browsers in the active-tab guard

- Status: BLOCKED — implementation and unit tests done; needs the owner's real-browser check
- Priority: P1
- Type: feature (owner approved 2026-12-21; `D-014`)
- Dependencies: None
- Owner: Claude Code engineering agent (code), product owner (manual check)

**Acceptance criteria**

- [x] Brave, Edge, Arc, Vivaldi, and Helium definitions use Chrome's dictionary addressed by bundle identifier; Safari/Chrome scripts unchanged; Automation usage text updated.
- [x] `SupportedBrowsersTests` pass; the popover lists only installed supported browsers.
- [ ] Manual: Automation prompt, active-tab redirect to the local blocked page, and attempt counting in Brave and Helium (installed here), plus Edge/Arc/Vivaldi if installed. Record Arc's result explicitly (`FU-023`).

### FB-015 — Zen/Firefox extension and native-messaging bridge

- Status: BLOCKED — implementation and automated tests done; needs the owner's real-browser check
- Priority: P0
- Type: feature (owner approved 2026-12-21; `D-015`)
- Dependencies: None
- Owner: Claude Code engineering agent (code), product owner (manual check)

**Acceptance criteria**

- [x] `FocusBarFirefoxExtension` blocks main-frame navigations, redirects already-open matching tabs at session start, returns tabs after the session (only to http(s)), retries a just-unblocked page once with the cache bypassed, and fails open on disconnect.
- [x] `FocusBarBrowserBridge` is embedded, unprivileged, size-bounded, and reports inactive when the app is unreachable; the helper target contains no bridge code.
- [x] App socket is 0600 with a same-UID check; never takes over a live socket or deletes a non-socket file; extension reports are validated against the active blocklist.
- [x] The manifest is written only on a user action and only to `~/Library/Application Support/Mozilla/NativeMessagingHosts` when Zen/Firefox is installed; **Disconnect** removes only FocusBar's file; launch repairs only a FocusBar manifest that points at a moved app.
- [x] Unit tests (protocol, server, installer, engine, end-to-end bridge executable) and Node extension tests pass.
- [x] Real Zen 1.27.1b: with the temporary add-on loaded, Zen launched `FocusBarBrowserBridge` from the Mozilla-folder manifest and the bridge exchanged state with the Debug app (2026-12-21). This also showed Zen ignores `zen/NativeMessagingHosts`; the installer was fixed.
- [ ] Manual in Zen (and Firefox if installed): a session redirects navigations and open tabs, attempts appear in history, quitting FocusBar lifts the block, the session end returns tabs, and no restart is needed.

### FB-017 — Install the extension from Settings

- Status: BLOCKED — code and automated tests done; needs the owner's click-through in Zen
- Priority: P1
- Type: feature (owner approved both routes 2026-12-21; `D-016`)
- Dependencies: FB-015
- Owner: Claude Code engineering agent (code), product owner (manual check)

**Acceptance criteria**

- [x] Build phase bundles `FocusBarBrowserGuard.xpi` with exactly the extension files, and `FocusBarBrowserGuard-signed.xpi` only when `signed-extension/focusbar-browser-guard.xpi` matches the source byte for byte (warning otherwise).
- [x] **Add to Zen/Firefox…** writes the manifest and opens the preferred package with that browser; the signed package is preferred; the unsigned one is offered only to Zen, with the `about:config` explanation; Firefox without a signed package is refused without changes.
- [x] **Update** appears when the connected extension is older than the bundled one; **Load temporarily…** copies the manifest location for about:debugging.
- [x] `scripts/sign-firefox-extension.sh` reads AMO credentials from the environment only, runs tests and lint, signs unlisted, and stores the signed package.
- [x] `BrowserExtensionInstallerTests`, `BundledExtensionPackageTests`, and the Node packaging tests pass (148 unit tests, 17 Node tests).
- [x] Manual (2026-12-21, Zen 1.27.1b, unsigned Debug build): after the owner set `xpinstall.signatures.required` to false, **Add to Zen…** showed Zen's install prompt, the extension installed permanently (`focusbar@kanharithsok.xpi` in the Zen profile), Zen launched the bridge, and Settings showed Connected.
- [ ] Manual: the installed extension reconnects after a Zen restart.
- [ ] Manual (after `FB-016`): signed build — **Add to Zen…** and **Add to Firefox…** install without any setting change.

## Backlog — captured, not scheduled

### FB-016 — Ship a Mozilla-signed Zen/Firefox extension

- Status: BACKLOG
- Priority: P1
- Type: distribution
- Dependencies: FB-015
- Owner: Product owner (addons.mozilla.org account and API keys)

**Scope:** Create addons.mozilla.org API credentials, bump the extension version if needed, run `WEB_EXT_API_KEY=… WEB_EXT_API_SECRET=… scripts/sign-firefox-extension.sh`, rebuild (the signed package is bundled automatically), verify **Add to Zen/Firefox…** with no setting change, and commit `signed-extension/focusbar-browser-guard.xpi` with the matching source. Never commit the credentials. Until then Zen needs its signature check off and Firefox can only load a temporary add-on (`FU-022`).



Add future work with `/factory-add-task`; do not insert speculative features directly here. `BACKLOG` tasks are not eligible for `/factory-next` until `/factory-plan` or the owner promotes them to `TODO`.

## Completed tasks

- **FB-001 — Verify the factory baseline** — DONE 2026-11-25. Factory validation PASS; Debug build PASS; 105 unit tests, 0 failures; signed UI smoke NOT RUN (no code-signing identity); no source/project/test changes. Evidence in the task block above and `.factory/WORK_LOG.md`.
- **FB-011 — Keep local edits made during an in-flight sync** — DONE 2026-12-21. Regression test fails against the old logic and passes now; 139 unit tests, 0 failures.
- **FB-013 — Restart Zen/Firefox only when the hosts block changes** — DONE 2026-12-21. `MozillaBrowserRestarterTests`; 139 unit tests, 0 failures.

Product milestones and their verification evidence live in `PLAN.md` §3 and §7.

## Task ID rules

- IDs are `FB-` plus a three-digit integer (`FB-001`).
- Never reuse or renumber an ID. Choose the next unused integer above the current highest.
- One task per `/factory-next` call.
- A task is `DONE` only when every acceptance criterion and required verification passed and the evidence is recorded.
