# Upstream sync

OpenCodeNext tracks two upstream sources. The workflow sync job
compares this file against upstream before every build and updates
it in the sync commit.

| Source | Upstream | Branch / pin | Synced |
| --- | --- | --- | --- |
| App shells (iOS + Android) | anomalyco/opencode-mobile | dev @ 246428c2d11069ddac184e84a2802cf412f9e89d | 2026-12-09 |
| Engine | anomalyco/opencode | 2.3.0 (a6b15d33daf6ab7d35569f6d711fdb630b9f04e7) | 2026-12-09 |

Mapping: upstream `ios/` lands at the repo root, upstream
`android/` lands in `android/`. Our files win conflicts:
`OpenCode/Engine/`, `.github/`, `README.md`, `OFFICIAL-SHELL.md`,
`UPSTREAM.md`, `AGENTS.md`. A conflict anywhere else stops the
sync and files an issue; the release proceeds on current code.

Engine updates are not automatic: a newer engine release files an
issue with the bundle-rebuild steps.
