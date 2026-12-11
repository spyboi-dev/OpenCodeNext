# Upstream sync

OpenCodeNext tracks three upstream sources. The workflow sync job
compares this file against upstream before every build and updates
it in the sync commit.

| Source | Upstream | Branch / pin | Synced |
| --- | --- | --- | --- |
| iOS shell | anomalyco/opencode-mobile | ios dev @ e528d98472913d74e9c13119c6b284ac4238529b | 2026-12-09 |
| Android shell | anomalyco/opencode-android | android dev @ a700677101aa002796345ab344f6e11f631a8d77 | 2026-12-09 |
| Engine | anomalyco/opencode | 2.5.1 (v2.5.1) | 2026-12-11 |

Mapping: upstream `ios/` lands at the repo root; the
opencode-android tree lands in `android/`. Our files win
conflicts: `OpenCode/Engine/`, `.github/`, `README.md`,
`OFFICIAL-SHELL.md`, `UPSTREAM.md`, `AGENTS.md`, and on Android
`android/app/src/main/kotlin/ai/opencode/app/engine/`, the
`AgentBrowser*` bridge under `android/feature/media/`,
`android/scripts/fetch-engine.sh`, and
`android/app/build.gradle.kts`. A conflict anywhere else stops
that shell's sync and files an issue; the release proceeds on
current code.

Updates are auto-adopted after verification (standing
authorization, 2026-12-09): shell syncs merge clean upstream
changes, and an engine update ships once the rebuilt bundle
passes the fixture and the serve smoke. Only an update that
cannot be verified, or a sync conflict, stops for an issue.
Routine updates never wait for an approval prompt.

Engine assets: iOS tool bundle v5 on boot script release `t10`;
Android engine archive on release `android-engine-v2.5.1`.
