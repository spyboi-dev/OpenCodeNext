# OpenCode for Android

Android build of OpenCodeNext. Kotlin, Jetpack Compose. The OpenCode
server runs on the phone in a foreground service on 127.0.0.1:41298.
Code, sessions, and tools stay on the device. Models connect over the
internet.

Based on the Android client in
[anomalyco/opencode-mobile](https://github.com/anomalyco/opencode-mobile).

## Features

From the official app:

- Sessions with streaming replies, tool calls, diffs, permissions, questions
- Session drawer: pinned, recents, search
- Voice (OpenAI, xAI, Gemini Live)
- Notifications when a session finishes or needs input

Added by this build:

- OpenCode server on-device, no pairing, no desktop host
- Native WebView bridge for `tools.browser.*`: tabs, navigation,
  DOM snapshots, JS evaluate, click and input, screenshots, dialogs,
  console and network diagnostics, downloads, uploads, HTML preview

## Install

Requires Android 13 or later on ARM64.

Download `OpenCode-<version>.apk` from
[Releases](https://github.com/spyboi-dev/OpenCodeNext/releases),
allow installs from your browser or file manager, and install.
First launch extracts the engine and opens a new session.

## Build

Requires JDK 17 and the Android SDK (Platform 37). The engine binary
is fetched from this repo's `android-engine-v0.1.0` release and
verified by SHA-256 before building:

```sh
bash scripts/fetch-engine.sh
./gradlew :app:assembleRelease
```

`bash build.sh` does both steps. Tests:
`bash scripts/check.sh`.

## Layout

- `app/`: application, engine service, startup
- `feature/`: composer, drawer, session, settings, transcript,
  voice, media (browser bridge)
- `server/`: transport and SSE events
- `core/`, `devtools/`: shared UI and tooling

Conventions: [AGENTS.md](AGENTS.md).

## License

MIT. See [LICENSE](LICENSE).
