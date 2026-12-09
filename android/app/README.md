# `:app` Module

Android application shell, dependency wiring, navigation/windows, and bundled local engine runtime.

## Key Components

- [`OpenCodeApplication`](src/main/kotlin/ai/opencode/app/OpenCodeApplication.kt) — Initializes `WebView.enableSlowWholeDocumentDraw()`, installs `LocalEngineHook.prepare` and `BrowserAttachHook.ensureAttached`, and boots `LocalEngineManager`.
- [`engine/LocalEngineManager`](src/main/kotlin/ai/opencode/app/engine/LocalEngineManager.kt) — Extracts `assets/engine/` into `filesDir/engine`, spawns `opencode serve --hostname 127.0.0.1 --port 41298` via `ld-linux-aarch64.so.1 --preload libsigsys_trap.so` (keeping `LD_PRELOAD` unset for child `/system/bin/sh` shells and setting `cwd=filesDir` for `./dns.conf`), and warms the default workspace.
- [`engine/LocalEngineService`](src/main/kotlin/ai/opencode/app/engine/LocalEngineService.kt) — Keeps the local engine alive under a `dataSync` foreground service notification and partial wake lock.
- [`AppFeature`](src/main/kotlin/ai/opencode/app/AppFeature.kt) / [`AppView`](src/main/kotlin/ai/opencode/app/AppView.kt) — Auto-connects to `This Device` (`http://127.0.0.1:41298`), renders `LocalStartupView` instead of pairing onboarding, and keeps the active session attached to `AgentBrowserBridge`.
- [`proguard-rules.pro`](proguard-rules.pro) — R8 keep rules for OkHttp IDN tables and `@JavascriptInterface` WebView bridges.
