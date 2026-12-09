# `:feature:media` Module

Media viewing, file previews, code highlighting, Mermaid rendering, interactive WebView browser tabs, and the headless agent browser automation bridge.

## Agent Browser Bridge (`browser/agent/`)

Implements `@opencode/plugin-browser` (`rpcID = "experimental.browser"`, `VERSION = 4`) on Android using offscreen Chromium `WebView` instances attached per session:

- [`AgentBrowserModels.kt`](src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserModels.kt) — Protocol wire types, explicit `JsonNull` `focusedTabID` serialization, outcome builders, and JSON string quoting.
- [`AgentBrowserScripts.kt`](src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserScripts.kt) — Document-start instrumentation (`fetch`/XHR capture, `error`/`unhandledrejection` console hooks), async JS evaluation bridge, `@eN` DOM semantic `snapshot`/`find`, `locatePoint` viewport scaling + click probe, and JS form/drag/upload helpers.
- [`AgentBrowserTabPool.kt`](src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserTabPool.kt) — Main-thread `WebView` lifecycle (`decorView` index `0`, `alpha = 0.001f`), scaled native touchscreen `MotionEvent` left-click dispatch with navigation deferral, screenshots (`fullPage` / element crop), diagnostics, downloads, and explicit `unsupported` responses for desktop CDP profiling (`trace.*`, `cpu.*`, `heap.*`, `lighthouse`).
- [`AgentBrowserBridge.kt`](src/main/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserBridge.kt) — Long-poll `/api/rpc/experimental.browser/attach`, `/api/event` SSE control stream, `state`/`command`/`result` RPC loop, and `ensureAttached`/`focusSession` coordination.
- Tests: [`AgentBrowserModelsTests.kt`](src/test/kotlin/ai/opencode/feature/media/browser/agent/AgentBrowserModelsTests.kt).
