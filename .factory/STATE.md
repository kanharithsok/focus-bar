# FocusBar Factory State

> Durable state for OpenCode sessions. Keep this concise and factual. Update only after inspecting the repository and completing verification.

- Last updated: 2026-12-21
- Current phase: Post-v1 maintenance / M8 browser coverage awaiting desktop checks
- Current task: None
- Task status: IDLE
- Last completed factory tasks: FB-011 (sync race), FB-013 (restart only on hosts change) — DONE 2026-12-21. FB-012, FB-014, FB-015, FB-017 are code-complete and BLOCKED on owner desktop checks.
- Last product milestone: M8 — browser coverage and hardening (implemented; real-browser and signed checks remain manual)
- Blockers: No code blocker. Signed UI smoke, signed helper check (`FB-012`), and real-browser checks (`FB-014`, `FB-015`) need a signed build and/or the owner on a real desktop; Mozilla signing (`FB-016`) needs the owner's AMO account. See `docs/FOLLOW_UPS.md`.
- Last verification: 2026-12-21 — M8 incl. install flow: 148 unit tests with 0 failures and no Swift warnings; 17 Node extension/packaging tests PASS; real Zen launched the bridge from the Mozilla-folder manifest. Earlier M8 run: Debug build PASS (`CODE_SIGNING_ALLOWED=NO`); 139 unit tests; bridge embedded and helper free of bridge code; helper `--self-test` ok. The in-flight sync regression test failed against the previous apply logic and passed with the fix. No commit or push. Signed UI smoke still NOT RUN (no identities).
- Previous verification: 2026-11-25 — FB-001 baseline: factory validation PASS; Debug build PASS (`CODE_SIGNING_ALLOWED=NO`); 105 unit tests with 0 failures; signed `FocusBarUITests` smoke NOT RUN because `security find-identity` reported zero code-signing identities. Working tree clean before/after; no application source, project, dependency, or test changes.

## Verified foundation

- **Product:** FocusBar v1.0.1 (build 2), native macOS 14+ menu-bar app (`MenuBarExtra` `.window`, `LSUIElement`). Milestones M1–M8 are implemented: session engine, intentions/history, Scatterfocus/capture, best-effort app blocking and an active-tab guard for Safari/Chrome/Brave/Edge/Arc/Vivaldi/Helium, statistics, opt-in system-wide hosts blocking through a signed `SMAppService` LaunchDaemon, opt-in folder-based multi-Mac sync, and an opt-in Zen/Firefox extension with a native-messaging bridge.
- **Architecture:** Views → `AppModel` / `@Observable` stores → services. `SessionManager` owns the explicit state machine and absolute `endDate` timing. `BlockingEngine` coordinates `AppBlocker`/`BrowserBlocker`; `SystemBlockingService`/`SystemBlockingClient` own helper registration, XPC, and the fail-open lease. `SyncCoordinator`/`FolderSyncEngine`/`SyncMerge` own optional folder sync. `BrowserExtensionBridge`/`BrowserBridgeServer` serve the Zen/Firefox extension over a user-only socket via the unprivileged `FocusBarBrowserBridge`; `BrowserExtensionInstaller` writes native-messaging manifests on Connect….
- **Persistence:** `PersistenceController` actor; versioned JSON envelopes, atomic writes, corrupt-file quarantine, newer-schema refusal. Data lives in `~/Library/Application Support/FocusBar/` unless the user enables sync.
- **Privileged helper:** `FocusBarHelper` validates XPC callers by a team-pinned code-signing requirement and refuses every caller without a valid team identifier (`D-013`), validates/expands hostnames, and atomically manages only its marked `/etc/hosts` section. The lease is fail-open (30 s lease, 8 s heartbeat).
- **Tests:** `FocusBarTests` covers session transitions/expiry/restore, persistence and corruption handling, hostname matching, hosts rendering/removal, blocking-plan decisions, app settings, and sync merge/tombstones/convergence. `FocusBarUITests` is a signed menu-bar/popover smoke test plus a screenshot test. Browser bridge, installer, restarter, extension-report validation, helper requirement, and in-flight sync edits are covered too. Last recorded run: 148 unit tests, 0 failures (2026-12-21); Node extension/packaging tests 17/17. Signed UI smoke remains NOT RUN in this environment (`FU-021`).
- **Toolchain:** macOS 27.2 (arm64), Xcode 27.2 (27B52), Swift 6.4.2 compiler with Swift 5 language mode, XcodeGen 2.48.0 (2.49.1 used for the M8 regeneration), Node v26 for extension tests. Deployment target macOS 14.0. Only third-party runtime dependency: `KeyboardShortcuts` 1.17.0 (SPM).
- **Git:** Branch `dev`; latest commit `eb6bc0c` (`test: verify FocusBar factory baseline`). M8 changes are uncommitted in the working tree, awaiting owner review. No commit, push, tag, or release was performed.
- **Factory package:** `bash scripts/validate-factory.sh` PASS on 2026-11-25. It validates required docs/state files, 10 factory commands, 17 required skills, command descriptions, skill folder/frontmatter names, skill descriptions, and coverage-matrix entries. OpenCode discovery for this repository lists all 10 `/factory-*` commands with the expected descriptions; the running session also discovered the 17 skills.
- **Documentation:** `AGENTS.md` remains the canonical agent instruction file; `PLAN.md` remains the milestone/verification history; `docs/ROADMAP.md` is the task-level factory roadmap; `docs/FOLLOW_UPS.md` is the durable register for known gaps.

## Session notes

- The factory was adopted from the `dak-peak` pattern on 2026-11-25 and adapted for a native macOS app. Web/backend/tenant/payment skills were replaced with Swift/SwiftUI, menu-bar UI, macOS permissions, privileged-helper security, browser automation, persistence/sync, accessibility, energy/performance, and diagnostics skills.
- `PLAN.md` remains the source of truth for milestone history and verification evidence. Do not rewrite its historical entries to make factory tasks look complete.
- Task IDs are `FB-NNN`. New work enters through `/factory-add-task` as `BACKLOG`; only `/factory-plan` or explicit owner direction promotes a task to `TODO`.
- No application source, `project.yml`, Xcode project, tests, dependencies, or product behavior changed during factory adoption.
- FB-001 completed (2026-11-25): factory validation PASS; Debug build PASS with `CODE_SIGNING_ALLOWED=NO`; 105 unit tests with 0 failures; signed `FocusBarUITests` smoke NOT RUN because the environment has zero code-signing identities. One benign Xcode AppIntents metadata warning; no Swift compiler warnings. Working tree clean before/after; no source/project/dependency/test changes. `FU-021` tracks the missing signed UI evidence. No dependency-ready `TODO` remains; `/factory-plan` should refine/promote a `BACKLOG` task, or `/factory-add-task` should capture new work.
- Manual verification remains outstanding for app hide/quit behavior, the global capture shortcut, notifications, start-at-login, force-quit/reboot helper cleanup, two-Mac sync, Firefox/Arc system-wide blocking, and a signed Accessibility/VoiceOver pass. These are tracked in `docs/FOLLOW_UPS.md` and `docs/ROADMAP.md`.
- Do not commit, push, tag, deploy, publish, reset data, or unregister the helper without explicit owner instruction.
- M8 (2026-12-21, owner-approved scope): Zen/Firefox extension + bridge (`D-015`, `FB-015`), Chromium tab guard (`D-014`, `FB-014`), restart-only-on-hosts-change (`FB-013`), helper fail-closed (`D-013`, `FB-012`), and in-flight sync race (`FB-011`). Implemented in a Claude Code session rather than `/factory-next`, one change set; all five tasks are recorded in the roadmap and work log.
- Next action: owner reviews and commits the M8 diff; runs `FB-017`/`FB-015` in Zen (Settings → Add to Zen… after setting `xpinstall.signatures.required` to false, then a session), `FB-014` Brave/Helium checks, and `FB-012` with the signed helper. Then `FB-016` (`scripts/sign-firefox-extension.sh` with the owner's AMO credentials).

## Active decisions needing owner input

- Release and distribution path: notarization/release automation and the Homebrew cask update process are not implemented. Determine whether v1 remains development-signed or moves to Developer ID notarization.
- Stable signing identity and team for builds that exercise the M6 helper; ad-hoc builds cannot register a usable daemon.
- Sign the Zen/Firefox extension through addons.mozilla.org (unlisted) with the owner's account (`FB-016`); the app already bundles and installs a signed package once it exists (`D-016`).
- Whether to move optional sync from folder snapshots to CloudKit (requires a paid Apple Developer Program membership and a product/privacy trade-off).
- Whether sync snapshots should gain end-to-end encryption or documented retention/export controls.
- Any new product feature or scope change; the product guardrails in `docs/PRODUCT.md` still apply.
