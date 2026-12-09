# OpenCode for Android (Standalone Local Engine)

Native Android client for [OpenCode](https://github.com/anomalyco/opencode) built in Kotlin with Jetpack Compose and Material 3, running a **self-contained on-device `opencode` ARM64 CLI engine** and a native **Chromium `WebView` bridge for `tools.browser.*`** inside a single APK — no desktop host or QR pairing required.

Based on [anomalyco/opencode-mobile](https://github.com/anomalyco/opencode-mobile) (Android client) and [anomalyco/opencode](https://github.com/anomalyco/opencode) (CLI/server & `@opencode/plugin-browser`).

## Highlights

- **Zero-Pairing On-Device Engine:** Automatically extracts and starts `opencode serve --hostname 127.0.0.1 --port 41298` inside a foreground service ([`LocalEngineService`](app/src/main/kotlin/ai/opencode/app/engine/LocalEngineService.kt)) and opens straight into `LocalStartupView` -> active session instead of a pairing wall.
- **Native `tools.browser.*` Support on Mobile:** Attaches headless on-device Chromium `WebView` tabs to `@opencode/plugin-browser` (`experimental.browser` RPC + `/api/event` SSE) via [`AgentBrowserBridge`](feature/media/src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserBridge.kt) and [`AgentBrowserTabPool`](feature/media/src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserTabPool.kt).
  - Supports tabs (`list`, `open`, `focus`, `close`), navigation (`navigate`, `back`, `forward`, `reload`, `stop`, `frames`), `@eN` DOM snapshots & element `find`, async JS `evaluate`, scaled native touchscreen `click` + JS input (`hover`, `drag`, `fill`, `fill_form`, `select`, `check`, `press`, `scroll`, `wait`), PNG/JPEG `screenshot` (`fullPage` / `ref` crop), JS `dialog` handling, `console` & `network.list`/`get` diagnostics, downloads/uploads, and HTML workspace `preview`.
  - Desktop CDP profiling endpoints (`trace.*`, `cpu.*`, `heap.*`, `lighthouse`) explicitly return `unsupported`.
- **Android Shell & Networking Compatibility:** Runs the `opencode` ELF binary via patched `ld-linux-aarch64.so.1` + `libsigsys_trap.so` without leaking `LD_PRELOAD` into Bionic `/system/bin/sh` child shells, resolves DNS via bundled `ca-certificates.crt` + `./dns.conf` (`cwd=filesDir`), and compiles/links with R8 minification in release builds.

## Install Prebuilt APK

Requirements: **Android 13+ (API 33+)** on **ARM64 (`arm64-v8a`)**.

1. Download **`OpenCode-<sha>.apk`** from the [GitHub Releases](https://github.com/spyboi-dev/OpenCodeNext/releases) page.
2. Open the APK on your phone, allow **Install unknown apps** when prompted, and install.
3. Launch **OpenCode** — on first start it unpacks the local engine and opens directly into `New Session`.

> Note: Release APKs published here are signed for direct sideloading. If switching between debug (`ai.opencode.mobilecode.debug`) and release (`ai.opencode.mobilecode`), they install side by side, though only one should actively bind port `41298` at a time.

## Build From Source

Requires **JDK 17** and **Android SDK (Platform 37)**.

Because GitHub limits individual repository files to 100 MB and the bundled ARM64 `opencode` binary is ~191 MB, the prebuilt engine assets live on the [android-engine-v0.1.0 release](https://github.com/spyboi-dev/OpenCodeNext/releases/tag/android-engine-v0.1.0) (`opencode-engine-aarch64.tar.gz`) and are fetched automatically before building:

```sh
# 1. Download and SHA-256 verify app/src/main/assets/engine/
bash scripts/fetch-engine.sh

# 2. Build debug or release APK
./gradlew :app:assembleDebug       # app/build/outputs/apk/debug/app-debug.apk
./gradlew :app:assembleRelease     # app/build/outputs/apk/release/*.apk

# Or use the all-in-one build script (also detects Termux/on-device ARM64 toolchains):
bash build.sh
BUILD_TYPE=release INSTALL=0 bash build.sh
```

Run tests and checks:

```sh
bash scripts/check.sh              # translations + assembleDebug + lintDebug + unit tests
./gradlew :feature:media:testDebugUnitTest --tests "ai.opencode.feature.media.browser.agent.AgentBrowserModelsTests"
```

## Architecture

- [`app/`](app/README.md) — Application bootstrap, [`LocalEngineManager`](app/src/main/kotlin/ai/opencode/app/engine/LocalEngineManager.kt), [`LocalEngineService`](app/src/main/kotlin/ai/opencode/app/engine/LocalEngineService.kt), [`LocalStartupView`](app/src/main/kotlin/ai/opencode/app/AppView.kt#L331), session browser attachment, and R8 rules ([`proguard-rules.pro`](app/proguard-rules.pro)).
- [`feature/media/`](feature/media/README.md) — In-app browser & `@opencode/plugin-browser` WebView automation bridge ([`AgentBrowserBridge`](feature/media/src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserBridge.kt), [`AgentBrowserTabPool`](feature/media/src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserTabPool.kt), [`AgentBrowserScripts`](feature/media/src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserScripts.kt), [`AgentBrowserModels`](feature/media/src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserModels.kt)).
- `server/` — Transport, SSE events, [`LocalEngineHook`](server/src/main/kotlin/ai/opencode/server/ServerLink.kt#L79), and [`BrowserAttachHook`](server/src/main/kotlin/ai/opencode/server/ServerLink.kt#L87).
- `core/`, `devtools/`, `feature/{composer,drawer,session,settings,system,transcript,voice}` — Native UI, session sync, and tool modules; parity tracking with upstream iOS lives in [`docs/parity/README.md`](docs/parity/README.md).

## Contributing

Issues and pull requests are welcome! See [AGENTS.md](AGENTS.md) for codebase conventions and module boundaries.

## License

Licensed under the [MIT License](LICENSE) (`Copyright (c) 2026 Anomaly`).
