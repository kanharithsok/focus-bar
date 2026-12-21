# FocusBar Factory Work Log

Append one concise section after each completed or blocked task. Do not delete history. Do not include focus-object text, capture/intention text, hostnames tied to a person, folder paths, secrets, or signing identities.

## Initial state
- Factory instructions installed on 2026-11-25. Product implementation was not changed; status must be determined by inspecting the repository.

## 2026-11-25 — Factory adoption — DONE (process only)
- Added the factory workflow adapted from the `dak-peak` setup: `.factory/` state/log/task template, 10 `/factory-*` OpenCode commands, 17 FocusBar-specific skills, `docs/` operating documents, prompts, and `scripts/validate-factory.sh`.
- Added `docs/ROADMAP.md` as the task-level `FB-NNN` roadmap and `docs/FOLLOW_UPS.md` as the durable register for known manual-verification and limitation entries.
- Updated `AGENTS.md` with the factory workflow and its durable state files. `PLAN.md` remains the milestone/verification history.
- Checks: `bash scripts/validate-factory.sh` PASS. Markdown/fence/link checks PASS. OpenCode discovery for this repository lists all 10 `/factory-*` commands; the running session discovered the 17 skills. No application build or test run during this process-only change; the last recorded baseline is 2026-11-11 (Debug build PASS, 105 unit tests 0 failures, signed UI smoke test PASS) from `PLAN.md` §7.
- No app source, `project.yml`, Xcode project, tests, dependencies, or product behavior changed. No commit, push, tag, deploy, or release was performed.
- Next: `/factory-next FB-001` — verify the factory baseline and record real build/test evidence.

## 2026-11-25 — FB-001 Verify the factory baseline — DONE
- Factory validation: PASS (`bash scripts/validate-factory.sh`); command discovery still lists all 10 `/factory-*` commands.
- Debug build: PASS — `xcodebuild -project FocusBar.xcodeproj -scheme FocusBar -configuration Debug -destination 'platform=macOS' build CODE_SIGNING_ALLOWED=NO`; `** BUILD SUCCEEDED **`. One benign Xcode AppIntents metadata warning (no AppIntents dependency); no Swift compiler warnings.
- Unit tests: PASS — `xcodebuild -project FocusBar.xcodeproj -scheme FocusBar -destination 'platform=macOS' test CODE_SIGNING_ALLOWED=NO`; **105 tests, 0 failures**; `** TEST SUCCEEDED **`.
- Signed `FocusBarUITests` smoke: NOT RUN — `security find-identity -v -p codesigning` reported 0 code-signing identities in this environment, so the signed scheme could not be exercised. Tracked as `FU-021`.
- Working tree clean before/after; `git diff --check` PASS. No application source, `project.yml`, Xcode project, dependencies, or tests changed. No commit, push, tag, deploy, or release performed.
- Next: no dependency-ready `TODO`; `/factory-plan` should refine/promote a `BACKLOG` or manual gate, or `/factory-add-task` should capture new work. Manual gates still require the owner on a real desktop.

## 2026-12-21 — M8 browser coverage and hardening (FB-011–FB-015) — PARTIAL
- Scope approved by the owner in a Claude Code session: build a Zen/Firefox extension instead of relying on the restart workaround, and add Chromium browsers to the tab guard. Three defects found during the review were fixed in the same change set.
- FB-011 DONE: `SyncCoordinator` re-merges the engine result with current local state and replaces stores before suspending; tombstones recorded mid-sync survive. New `testLocalEditsDuringAnInFlightSyncSurvive` failed against the old logic (a finished session and a new capture dropped, a deleted capture returned) and passes now.
- FB-012 BLOCKED (signed check): `HelperClientRequirement` moved to `FocusBarShared` and no longer falls back to `anchor apple generic`; without a valid team identifier the helper refuses all XPC clients (`D-013`). Unit tests pass; helper `--self-test` ok.
- FB-013 DONE: `MozillaBrowserRestarter` restarts only when the marked hosts section flips, is driven by every `BlockingEngine` reconfiguration, and skips browsers with a connected extension.
- FB-014 BLOCKED (manual): Brave, Edge, Arc, Vivaldi, Helium added to the AppleScript guard by bundle ID (`D-014`). Brave and Helium dictionaries confirmed by `sdef`; runtime redirect not yet checked.
- FB-015 BLOCKED (manual): `FocusBarFirefoxExtension`, `FocusBarBrowserBridge`, `BrowserBridgeServer`, `BrowserExtensionBridge`, `BrowserExtensionInstaller`, Settings Connect…/Disconnect, popover status (`D-015`). `xcodegen generate` regenerated the project from `project.yml`.
- Checks: Debug build PASS; unit tests **139, 0 failures** (105 before); `node --test scripts/firefox-extension.test.mjs` 14/14; bridge at `Contents/MacOS/FocusBarBrowserBridge`; the helper binary has no bridge symbols; `scripts/package-firefox-extension.sh` produced an unsigned `.xpi` under the ignored `build/`. Signed UI smoke NOT RUN (no identities, `FU-021`).
- New follow-ups: `FU-022` (Mozilla signing, `FB-016`), `FU-023` (real-browser checks), `FU-024` (extension limits, accepted), `FU-025` (signed helper check). `FU-011`/`FU-012` dispositions updated.
- No commit, push, tag, deploy, signing change, helper registration, or user-data reset.

## 2026-12-21 — FB-017 Install the extension from Settings (and FB-015 manifest fix) — PARTIAL
- Owner test in real Zen 1.27.1b: the temporary add-on loaded but never connected. Diagnosis: Zen reads native-messaging manifests only from `~/Library/Application Support/Mozilla/NativeMessagingHosts` (copying the manifest there made Zen launch the bridge within ~35 s). The installer now writes one shared manifest there; the stray FocusBar file in `zen/NativeMessagingHosts` was removed (Bitwarden's untouched).
- Owner asked for a simpler setup and approved both install routes (`D-016`): **Add to Zen/Firefox…** writes the manifest and opens a bundled `.xpi` with the browser; the signed package is preferred and bundled only when it matches the source; the unsigned package is offered to Zen only, with the `about:config` explanation (Zen's `MOZ_REQUIRE_SIGNING` is false). **Update** and **Load temporarily…** added. New `scripts/bundle-firefox-extension.sh` build phase (`project.yml` postCompileScripts; `ENABLE_USER_SCRIPT_SANDBOXING: NO` on the app target) and `scripts/sign-firefox-extension.sh` (credentials from the environment only).
- Checks: 148 unit tests, 0 failures, no Swift warnings; 17 Node tests (3 new packaging tests); `xcodegen generate` regenerated the project.
- Pending: owner click-through in Zen (`FB-017`), session behavior (`FB-015`), Mozilla signing (`FB-016`). New `FU-026` (unsigned route trade-off); `FU-022` updated.
- No commit, push, signing, or browser-setting change.
- Owner check (same day): unsigned **Add to Zen…** worked in Zen 1.27.1b. Zen's install prompt appeared, the extension was installed permanently in the profile, Zen launched the bridge, and Settings showed Connected. Still pending: reconnect after a Zen restart, and the session redirect checks (`FB-015`).
