package ai.opencode.feature.media.browser.agent

import ai.opencode.core.dependencies.AppContext
import ai.opencode.core.dependencies.dependency
import ai.opencode.core.log.AppLog
import ai.opencode.core.scene.ActiveScene
import ai.opencode.server.OpenCodeServer
import ai.opencode.server.OpenCodeTransport
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Looper
import android.os.SystemClock
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.webkit.ConsoleMessage
import android.webkit.JavascriptInterface
import android.webkit.JsPromptResult
import android.webkit.JsResult
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.Request
import java.io.ByteArrayOutputStream
import java.io.File
import java.lang.ref.WeakReference
import java.util.Base64
import java.util.Collections
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.resume

/**
 * Owns Chromium [WebView] tabs driven by `@opencode/plugin-browser` for each attached session.
 * All [WebView] inspection, layout, input dispatch, and drawing execute safely on the main thread.
 */
internal class AgentBrowserTabPool(
    private val onStateDirty: suspend (sessionID: String) -> Unit,
) {
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val sessions = ConcurrentHashMap<String, SessionTabs>()
    private val pendingAsync = ConcurrentHashMap<String, CompletableDeferred<String>>()
    private val nextNetworkSeq = AtomicInteger(1)
    private var slowDrawEnabled = false
    private var offscreenHostRef: WeakReference<FrameLayout>? = null
    private var offscreenActivityRef: WeakReference<Activity>? = null

    private class SessionTabs {
        val tabs = Collections.synchronizedMap(LinkedHashMap<String, TabHolder>())
        @Volatile var focusedTabID: String? = null
        val previewTabsByPath = ConcurrentHashMap<String, String>()
    }

    private class PendingDialog(
        val type: String,
        val message: String,
        val defaultValue: String,
        val result: JsResult,
    ) {
        fun toJson(): JsonObject = buildJsonObject {
            put("type", AgentBrowserProtocol.clampShort(type))
            put("message", AgentBrowserProtocol.clampText(message))
            put("defaultValue", AgentBrowserProtocol.clampShort(defaultValue))
        }
    }

    private class TabHolder(
        val sessionID: String,
        val id: String,
        val server: OpenCodeServer,
        val directory: String,
    ) {
        @Volatile var webView: WebView? = null
        @Volatile var url: String = "about:blank"
        @Volatile var title: String = ""
        @Volatile var loading: Boolean = false
        @Volatile var loadError: String? = null
        @Volatile var canGoBack: Boolean = false
        @Volatile var canGoForward: Boolean = false
        @Volatile var generation: Int = 0
        @Volatile var pendingLoad: CompletableDeferred<Unit>? = null
        @Volatile var pendingDialog: PendingDialog? = null

        val consoleEntries = ArrayList<BrowserConsoleEntry>()
        var consoleDropped = 0
        val consoleSeq = AtomicInteger(1)

        val networkMap = LinkedHashMap<String, BrowserNetworkEntry>()
        var networkDropped = 0

        val artifacts = LinkedHashMap<String, ArtifactEntry>()

        fun snapshotTab(): BrowserTab = BrowserTab(
            id = id,
            url = url,
            title = title,
            loading = loading,
            loadError = loadError,
            canGoBack = canGoBack,
            canGoForward = canGoForward,
            generation = generation,
        )
    }

    private data class ArtifactEntry(
        val id: String,
        val name: String,
        val mime: String,
        val bytes: ByteArray,
        val state: String,
    )

    fun currentState(sessionID: String): BrowserState {
        val bucket = sessions[sessionID] ?: return BrowserState(emptyList(), null)
        val tabs = synchronized(bucket.tabs) { bucket.tabs.values.map { it.snapshotTab() } }
        val focused = bucket.focusedTabID?.takeIf { id -> tabs.any { it.id == id } } ?: tabs.firstOrNull()?.id
        return BrowserState(tabs = tabs, focusedTabID = focused)
    }

    suspend fun closeSession(sessionID: String) {
        val removed = sessions.remove(sessionID) ?: return
        val holders = synchronized(removed.tabs) {
            val copy = removed.tabs.values.toList()
            removed.tabs.clear()
            copy
        }
        withContext(Dispatchers.Main) {
            holders.forEach { destroyTab(it) }
        }
    }

    suspend fun execute(
        sessionID: String,
        server: OpenCodeServer,
        directory: String,
        cmd: BrowserCommandWire,
        publishState: suspend (BrowserState) -> Unit,
    ): JsonObject {
        val type = cmd.type
        val action = cmd.action
        val bucket = sessions.getOrPut(sessionID) { SessionTabs() }

        if (type in UNSUPPORTED_ACTIONS) {
            return BrowserOutcomes.failure(
                "unsupported",
                "Operation 'browser.$type' requires desktop Chromium DevTools (CDP) and is not supported in Android WebView.",
            )
        }

        if (type == "tabs.list") {
            return BrowserOutcomes.success(currentState(sessionID).toJson())
        }

        if (type == "tabs.open") {
            val rawUrl = action.str("url") ?: "about:blank"
            val focus = action.bool("focus") ?: true
            val holder = createTab(sessionID, server, directory, rawUrl, focus, bucket)
            awaitNavigationIfPending(holder, timeoutMs = 20_000)
            publishState(currentState(sessionID))
            return BrowserOutcomes.success(holder.snapshotTab().toJson())
        }

        if (type == "preview") {
            val path = action.str("path") ?: return BrowserOutcomes.failure("invalid_path", "Missing preview path.")
            return handleFilePreview(sessionID, server, directory, path, existingTabID = null, bucket = bucket, publishState = publishState)
        }

        val tabID = cmd.tabID
            ?: return BrowserOutcomes.failure("tab_unavailable", "Missing tabID for browser.$type.")
        val holder = synchronized(bucket.tabs) { bucket.tabs[tabID] }
            ?: return BrowserOutcomes.failure("tab_unavailable", "Tab $tabID is not open in this session.")

        // Enforce document generation guard when present on ref/frame actions.
        if (cmd.generation != null && cmd.generation != holder.generation && type in GENERATION_SENSITIVE_ACTIONS) {
            return BrowserOutcomes.failure(
                "document_changed",
                "The page navigated (generation ${holder.generation} != ${cmd.generation}). Refresh snapshot({ tabID }) before retrying.",
            )
        }

        return when (type) {
            "tabs.focus" -> {
                bucket.focusedTabID = holder.id
                publishState(currentState(sessionID))
                BrowserOutcomes.success(holder.snapshotTab().toJson())
            }
            "tabs.close" -> {
                synchronized(bucket.tabs) { bucket.tabs.remove(holder.id) }
                if (bucket.focusedTabID == holder.id) {
                    bucket.focusedTabID = synchronized(bucket.tabs) { bucket.tabs.keys.firstOrNull() }
                }
                bucket.previewTabsByPath.entries.removeIf { it.value == holder.id }
                withContext(Dispatchers.Main) { destroyTab(holder) }
                val state = currentState(sessionID)
                publishState(state)
                BrowserOutcomes.success(state.toJson())
            }
            "navigate" -> {
                val url = action.str("url") ?: return BrowserOutcomes.failure("navigation_failed", "Missing url.")
                startNavigation(holder) { webView -> webView.loadUrl(url) }
                awaitNavigationIfPending(holder, timeoutMs = 25_000)
                publishState(currentState(sessionID))
                holder.loadError?.let {
                    if (holder.url == "about:blank" && url != "about:blank") {
                        return BrowserOutcomes.failure("navigation_failed", it)
                    }
                }
                BrowserOutcomes.success(holder.snapshotTab().toJson())
            }
            "navigate.path" -> {
                val path = action.str("path") ?: return BrowserOutcomes.failure("invalid_path", "Missing workspace file path.")
                handleFilePreview(sessionID, server, directory, path, existingTabID = holder.id, bucket = bucket, publishState = publishState)
            }
            "back" -> {
                val moved = withContext(Dispatchers.Main) {
                    val wv = holder.webView ?: return@withContext false
                    if (!wv.canGoBack()) return@withContext false
                    holder.pendingLoad = CompletableDeferred()
                    holder.loading = true
                    wv.goBack()
                    true
                }
                if (moved) awaitNavigationIfPending(holder, timeoutMs = 15_000)
                withContext(Dispatchers.Main) { syncNavFlags(holder) }
                publishState(currentState(sessionID))
                BrowserOutcomes.success(holder.snapshotTab().toJson())
            }
            "forward" -> {
                val moved = withContext(Dispatchers.Main) {
                    val wv = holder.webView ?: return@withContext false
                    if (!wv.canGoForward()) return@withContext false
                    holder.pendingLoad = CompletableDeferred()
                    holder.loading = true
                    wv.goForward()
                    true
                }
                if (moved) awaitNavigationIfPending(holder, timeoutMs = 15_000)
                withContext(Dispatchers.Main) { syncNavFlags(holder) }
                publishState(currentState(sessionID))
                BrowserOutcomes.success(holder.snapshotTab().toJson())
            }
            "reload" -> {
                val ignoreCache = action.bool("ignoreCache") ?: false
                startNavigation(holder) { wv ->
                    if (ignoreCache) wv.clearCache(false)
                    wv.reload()
                }
                awaitNavigationIfPending(holder, timeoutMs = 25_000)
                publishState(currentState(sessionID))
                BrowserOutcomes.success(holder.snapshotTab().toJson())
            }
            "stop" -> {
                withContext(Dispatchers.Main) {
                    holder.webView?.stopLoading()
                    holder.loading = false
                    holder.pendingLoad?.complete(Unit)
                    holder.pendingLoad = null
                }
                publishState(currentState(sessionID))
                BrowserOutcomes.success(holder.snapshotTab().toJson())
            }
            "frames" -> handleFrames(holder)
            "snapshot" -> handleSnapshot(holder, action, query = null)
            "find" -> handleSnapshot(holder, action, query = action.str("text"))
            "evaluate" -> handleEvaluate(holder, action)
            "click" -> handleClick(holder, action)
            "hover" -> handleMouseJs(holder, action.str("ref"), "hover", emptyObject())
            "drag" -> handleDrag(holder, action)
            "fill" -> handleFill(holder, action)
            "fill_form" -> handleFillForm(holder, action)
            "select" -> handleSelect(holder, action)
            "check" -> handleCheck(holder, action)
            "press" -> handlePress(holder, action)
            "scroll" -> handleScroll(holder, action)
            "wait" -> handleWait(holder, action)
            "screenshot" -> handleScreenshot(holder, action)
            "dialog" -> handleDialog(holder, action)
            "files.upload" -> handleFilesUpload(holder, action, cmd.files, isDrop = false)
            "files.drop" -> handleFilesUpload(holder, action, cmd.files, isDrop = true)
            "files.list" -> handleFilesList(holder)
            "files.get" -> handleFilesGet(holder, action)
            "console" -> handleConsole(holder, action)
            "network.list" -> handleNetworkList(holder, action)
            "network.get" -> handleNetworkGet(holder, action)
            else -> BrowserOutcomes.failure("unsupported", "Unknown browser action '$type'.")
        }
    }

    private suspend fun createTab(
        sessionID: String,
        server: OpenCodeServer,
        directory: String,
        url: String,
        focus: Boolean,
        bucket: SessionTabs,
    ): TabHolder {
        val tabID = AgentBrowserProtocol.newTabID()
        val holder = TabHolder(sessionID, tabID, server, directory).apply {
            this.url = url
            this.loading = url != "about:blank"
            if (url != "about:blank") this.pendingLoad = CompletableDeferred()
        }
        synchronized(bucket.tabs) {
            bucket.tabs[tabID] = holder
        }
        if (focus || bucket.focusedTabID == null) {
            bucket.focusedTabID = tabID
        }
        withContext(Dispatchers.Main) {
            ensureSlowDrawEnabled()
            val wv = buildWebView(holder)
            holder.webView = wv
            wv.loadUrl(url)
        }
        return holder
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun buildWebView(holder: TabHolder): WebView {
        val appContext = dependency(AppContext)
        val wv = WebView(appContext)
        attachOffscreenIfPossible(wv)
        layoutHeadless(wv, DEFAULT_WIDTH, DEFAULT_HEIGHT)

        wv.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            useWideViewPort = true
            loadWithOverviewMode = true
            mixedContentMode = WebSettings.MIXED_CONTENT_COMPATIBILITY_MODE
            allowFileAccess = false
            allowContentAccess = false
            javaScriptCanOpenWindowsAutomatically = false
            setSupportMultipleWindows(false)
            cacheMode = WebSettings.LOAD_DEFAULT
        }
        wv.addJavascriptInterface(JsBridge(holder), "__ocBridge")
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            runCatching {
                WebViewCompat.addDocumentStartJavaScript(wv, AgentBrowserScripts.INSTRUMENTATION_SCRIPT, setOf("*"))
            }
        }
        wv.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                val targetUrl = request.url?.toString() ?: return true
                val scheme = request.url?.scheme?.lowercase() ?: ""
                if (scheme in ALLOWED_SCHEMES || targetUrl == "about:blank" || targetUrl == "about:srcdoc") {
                    if (request.isForMainFrame && targetUrl.substringBefore('#') != holder.url.substringBefore('#')) {
                        if (holder.pendingLoad == null || holder.pendingLoad?.isCompleted == true) {
                            holder.pendingLoad = CompletableDeferred()
                        }
                        holder.loading = true
                    }
                    return false
                }
                return true
            }

            override fun onPageStarted(view: WebView, url: String?, favicon: android.graphics.Bitmap?) {
                if (url != null) holder.url = url
                if (holder.pendingLoad == null || holder.pendingLoad?.isCompleted == true) {
                    holder.pendingLoad = CompletableDeferred()
                }
                holder.generation += 1
                holder.loading = true
                holder.loadError = null
                syncNavFlags(holder)
                view.evaluateJavascript(AgentBrowserScripts.INSTRUMENTATION_SCRIPT, null)
            }

            override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
                if (url != null && url != holder.url) {
                    holder.url = url
                    holder.generation += 1
                }
                syncNavFlags(holder)
            }

            override fun onPageFinished(view: WebView, url: String?) {
                if (url != null) holder.url = url
                holder.title = view.title?.takeIf { it.isNotBlank() } ?: holder.title
                holder.loading = false
                syncNavFlags(holder)
                view.evaluateJavascript(AgentBrowserScripts.INSTRUMENTATION_SCRIPT, null)
                holder.pendingLoad?.complete(Unit)
                holder.pendingLoad = null
                notifyStateChangedAsync(holder.sessionID)
            }

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (!request.isForMainFrame) return
                holder.loadError = error.description?.toString()?.takeIf { it.isNotBlank() } ?: "Navigation error (${error.errorCode})"
                holder.loading = false
                holder.pendingLoad?.complete(Unit)
                holder.pendingLoad = null
                notifyStateChangedAsync(holder.sessionID)
            }

            override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, errorResponse: WebResourceResponse) {
                if (request.isForMainFrame) {
                    recordNativeNetwork(holder, request, statusCode = errorResponse.statusCode, failure = null)
                }
            }

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                recordNativeNetwork(holder, request, statusCode = null, failure = null)
                return null
            }
        }
        wv.webChromeClient = object : WebChromeClient() {
            override fun onReceivedTitle(view: WebView, title: String?) {
                if (!title.isNullOrBlank()) holder.title = title
            }

            override fun onConsoleMessage(msg: ConsoleMessage): Boolean {
                val lvl = when (msg.messageLevel()) {
                    ConsoleMessage.MessageLevel.ERROR -> "error"
                    ConsoleMessage.MessageLevel.WARNING -> "warning"
                    ConsoleMessage.MessageLevel.DEBUG -> "debug"
                    else -> "info"
                }
                recordConsole(holder, lvl, msg.message() ?: "", msg.sourceId(), msg.lineNumber(), 0)
                return false
            }

            override fun onJsAlert(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                holder.pendingDialog?.result?.cancel()
                holder.pendingDialog = PendingDialog("alert", message ?: "", "", result)
                return true
            }

            override fun onJsConfirm(view: WebView, url: String?, message: String?, result: JsResult): Boolean {
                holder.pendingDialog?.result?.cancel()
                holder.pendingDialog = PendingDialog("confirm", message ?: "", "", result)
                return true
            }

            override fun onJsPrompt(view: WebView, url: String?, message: String?, defaultValue: String?, result: JsPromptResult): Boolean {
                holder.pendingDialog?.result?.cancel()
                holder.pendingDialog = PendingDialog("prompt", message ?: "", defaultValue ?: "", result)
                return true
            }
        }
        wv.setDownloadListener { downloadUrl, _, _, mimetype, _ ->
            holder.loading = false
            holder.pendingLoad?.complete(Unit)
            holder.pendingLoad = null
            if (!downloadUrl.isNullOrBlank()) {
                captureDownloadAsync(holder, downloadUrl, mimetype)
            }
        }
        return wv
    }

    private fun attachOffscreenIfPossible(wv: WebView) {
        val activity = ActiveScene.activity(null) ?: return
        val decor = activity.window?.decorView as? ViewGroup ?: return
        var host = if (offscreenActivityRef?.get() === activity) offscreenHostRef?.get() else null
        if (host == null || host.parent !== decor) {
            host = FrameLayout(activity).apply {
                alpha = 0.001f
                importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                isClickable = false
                isFocusable = false
                isFocusableInTouchMode = false
            }
            decor.addView(host, 0, ViewGroup.LayoutParams(DEFAULT_WIDTH, DEFAULT_HEIGHT))
            offscreenActivityRef = WeakReference(activity)
            offscreenHostRef = WeakReference(host)
        }
        host.addView(wv, FrameLayout.LayoutParams(DEFAULT_WIDTH, DEFAULT_HEIGHT))
    }

    private fun layoutHeadless(wv: WebView, width: Int, height: Int) {
        val params = wv.layoutParams
        if (params != null && (params.width != width || params.height != height)) {
            params.width = width
            params.height = height
            wv.layoutParams = params
        }
        wv.measure(
            View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(height, View.MeasureSpec.EXACTLY),
        )
        wv.layout(0, 0, width, height)
    }

    private fun ensureSlowDrawEnabled() {
        if (!slowDrawEnabled) {
            slowDrawEnabled = true
            runCatching { WebView.enableSlowWholeDocumentDraw() }
        }
    }

    private fun destroyTab(holder: TabHolder) {
        holder.pendingDialog?.result?.cancel()
        holder.pendingDialog = null
        holder.pendingLoad?.complete(Unit)
        holder.pendingLoad = null
        holder.webView?.let { wv ->
            runCatching {
                wv.stopLoading()
                wv.setDownloadListener(null)
                wv.removeJavascriptInterface("__ocBridge")
                (wv.parent as? ViewGroup)?.removeView(wv)
                wv.destroy()
            }
        }
        holder.webView = null
    }

    private suspend fun startNavigation(holder: TabHolder, trigger: (WebView) -> Unit) {
        withContext(Dispatchers.Main) {
            val wv = holder.webView ?: return@withContext
            holder.pendingLoad?.complete(Unit)
            holder.pendingLoad = CompletableDeferred()
            holder.loading = true
            holder.loadError = null
            trigger(wv)
        }
    }

    private suspend fun awaitNavigationIfPending(holder: TabHolder, timeoutMs: Long) {
        val deferred = holder.pendingLoad ?: return
        withTimeoutOrNull(timeoutMs) { deferred.await() }
        withContext(Dispatchers.Main) {
            holder.title = holder.webView?.title?.takeIf { it.isNotBlank() } ?: holder.title
            holder.url = holder.webView?.url ?: holder.url
            syncNavFlags(holder)
        }
    }

    private fun syncNavFlags(holder: TabHolder) {
        val wv = holder.webView ?: return
        holder.canGoBack = wv.canGoBack()
        holder.canGoForward = wv.canGoForward()
        if (!wv.title.isNullOrBlank()) holder.title = wv.title ?: holder.title
    }

    private suspend fun handleFilePreview(
        sessionID: String,
        server: OpenCodeServer,
        directory: String,
        path: String,
        existingTabID: String?,
        bucket: SessionTabs,
        publishState: suspend (BrowserState) -> Unit,
    ): JsonObject {
        val isHtml = path.endsWith(".html", ignoreCase = true) || path.endsWith(".htm", ignoreCase = true)
        if (!isHtml) {
            return BrowserOutcomes.success(buildJsonObject { put("path", path) })
        }
        val html = readWorkspaceFileText(server, directory, path)
            ?: return BrowserOutcomes.failure("preview_unavailable", "Could not read HTML file '$path' from workspace.")

        val syntheticUrl = "workspace://$sessionID/${path.trimStart('/')}"
        val baseUrl = server.endpoint("/api/fs/raw/${path.trimStart('/')}", listOf("location[directory]" to directory))?.toString()
            ?: "http://127.0.0.1/"

        val targetId = existingTabID ?: bucket.previewTabsByPath[path]
        val existingHolder = targetId?.let { id -> synchronized(bucket.tabs) { bucket.tabs[id] } }
        val holder = existingHolder ?: createTab(sessionID, server, directory, "about:blank", focus = true, bucket = bucket).also {
            bucket.previewTabsByPath[path] = it.id
        }
        bucket.focusedTabID = holder.id
        startNavigation(holder) { wv ->
            wv.loadDataWithBaseURL(baseUrl, html, "text/html", "UTF-8", syntheticUrl)
        }
        awaitNavigationIfPending(holder, timeoutMs = 15_000)
        holder.url = syntheticUrl
        publishState(currentState(sessionID))
        return BrowserOutcomes.success(
            buildJsonObject {
                put("path", path)
                put("tabID", holder.id)
                put("url", holder.url)
                put("tab", holder.snapshotTab().toJson())
            },
        )
    }

    private suspend fun readWorkspaceFileText(server: OpenCodeServer, directory: String, relPath: String): String? =
        withContext(Dispatchers.IO) {
            val localFile = File(directory, relPath)
            if (localFile.exists() && localFile.isFile && localFile.length() <= AgentBrowserProtocol.MAX_FILE_BYTES) {
                return@withContext runCatching { localFile.readText(Charsets.UTF_8) }.getOrNull()
            }
            val url = server.endpoint(
                "/api/fs/read/${relPath.trimStart('/')}",
                listOf("location[directory]" to directory),
            ) ?: return@withContext null
            val builder = Request.Builder().url(url).get().header("Accept", "application/json")
            server.authorize(builder)
            val client = dependency(OpenCodeTransport).request
            runCatching {
                client.newCall(builder.build()).execute().use { resp ->
                    if (!resp.isSuccessful) return@use null
                    val raw = resp.body.string()
                    val obj = AgentBrowserProtocol.json.parseToJsonElement(raw).jsonObject
                    val content = obj["content"]?.jsonPrimitive?.content ?: obj["data"]?.jsonObject?.get("content")?.jsonPrimitive?.content
                    content
                }
            }.getOrNull()
        }

    private suspend fun handleFrames(holder: TabHolder): JsonObject {
        val raw = evalSync(holder, "${AgentBrowserScripts.INSTRUMENTATION_SCRIPT}\nwindow.__ocAgent.frames();")
        val arr = raw?.let { runCatching { AgentBrowserProtocol.json.parseToJsonElement(it).jsonArray }.getOrNull() }
            ?: JsonArray(listOf(buildJsonObject {
                put("id", "main")
                put("url", holder.url)
                put("name", "")
            }))
        return BrowserOutcomes.success(
            buildJsonObject {
                put("tab", holder.snapshotTab().toJson())
                put("frames", arr)
            },
        )
    }

    private suspend fun handleSnapshot(holder: TabHolder, action: JsonObject, query: String?): JsonObject {
        val opts = buildJsonObject {
            action.str("ref")?.let { put("ref", it) }
            action["depth"]?.jsonPrimitive?.intOrNull?.let { put("depth", it) }
            action.bool("boxes")?.let { put("boxes", it) }
            action.bool("interactive")?.let { put("interactive", it) }
            action["maxChars"]?.jsonPrimitive?.intOrNull?.let { put("maxChars", it) }
            action["maxLines"]?.jsonPrimitive?.intOrNull?.let { put("maxLines", it) }
            query?.let { put("query", it) }
        }
        val raw = evalSync(
            holder,
            "${AgentBrowserScripts.INSTRUMENTATION_SCRIPT}\nwindow.__ocAgent.snapshot(${opts});",
        ) ?: return BrowserOutcomes.failure("operation_failed", "Could not read page DOM snapshot.")
        val parsed = AgentBrowserProtocol.json.parseToJsonElement(raw).jsonObject
        if (parsed.bool("ok") != true) {
            return BrowserOutcomes.failure(
                parsed.str("code") ?: "operation_failed",
                parsed.str("message") ?: "Snapshot failed.",
            )
        }
        return BrowserOutcomes.success(
            buildJsonObject {
                put("tab", holder.snapshotTab().toJson())
                put("content", AgentBrowserProtocol.clampText(parsed.str("content") ?: ""))
                put("truncated", parsed.bool("truncated") ?: false)
            },
        )
    }

    private suspend fun handleEvaluate(holder: TabHolder, action: JsonObject): JsonObject {
        val script = action.str("script")
            ?: return BrowserOutcomes.failure("operation_failed", "Missing evaluate script.")
        val ref = action.str("ref")
        val callId = UUID.randomUUID().toString()
        val deferred = CompletableDeferred<String>()
        pendingAsync[callId] = deferred
        val js = AgentBrowserScripts.evalAsyncCall(callId, script, ref)
        val launched = withContext(Dispatchers.Main) {
            val wv = holder.webView ?: return@withContext false
            wv.evaluateJavascript(js, null)
            true
        }
        if (!launched) {
            pendingAsync.remove(callId)
            return BrowserOutcomes.failure("tab_unavailable", "Tab WebView is no longer active.")
        }
        val answer = withTimeoutOrNull(25_000) { deferred.await() }
        pendingAsync.remove(callId)
        if (answer == null) {
            return BrowserOutcomes.failure("operation_failed", "evaluate timed out after 25s.")
        }
        val obj = runCatching { AgentBrowserProtocol.json.parseToJsonElement(answer).jsonObject }.getOrNull()
            ?: return BrowserOutcomes.failure("operation_failed", "Invalid JSON returned from page evaluation.")
        if (obj.bool("ok") != true) {
            return BrowserOutcomes.failure(
                obj.str("code") ?: "operation_failed",
                obj.str("message") ?: "Script evaluation failed.",
            )
        }
        val value = obj["value"] ?: JsonNull
        withContext(Dispatchers.Main) { syncNavFlags(holder) }
        return BrowserOutcomes.success(
            buildJsonObject {
                put("tab", holder.snapshotTab().toJson())
                put("value", value)
            },
        )
    }

    private suspend fun handleClick(holder: TabHolder, action: JsonObject): JsonObject {
        val ref = action.str("ref") ?: return BrowserOutcomes.failure("operation_failed", "Missing ref.")
        val button = action.str("button") ?: "left"
        val count = action["count"]?.jsonPrimitive?.intOrNull ?: 1
        val modifiers = (action["modifiers"] as? JsonArray)?.mapNotNull { it.jsonPrimitive.content }.orEmpty()
        val opts = buildJsonObject {
            put("button", button)
            put("count", count)
            if (modifiers.isNotEmpty()) {
                put("modifiers", buildJsonArray { modifiers.forEach { add(JsonPrimitive(it)) } })
            }
        }
        if (button == "left" && count == 1 && modifiers.isEmpty()) {
            val probeRaw = evalSync(
                holder,
                "${AgentBrowserScripts.INSTRUMENTATION_SCRIPT}\nwindow.__ocAgent.locatePoint(${AgentBrowserProtocol.quoteJson(ref)}, true);",
            )
            val probeObj = probeRaw?.let { runCatching { AgentBrowserProtocol.json.parseToJsonElement(it).jsonObject }.getOrNull() }
            if (probeObj != null && probeObj.bool("ok") != true) {
                return BrowserOutcomes.failure(
                    probeObj.str("code") ?: "operation_failed",
                    probeObj.str("message") ?: "Action failed.",
                )
            }
            if (probeObj != null && probeObj.bool("ok") == true) {
                val cssX = probeObj["x"]?.jsonPrimitive?.doubleOrNull
                val cssY = probeObj["y"]?.jsonPrimitive?.doubleOrNull
                val ox = probeObj["ox"]?.jsonPrimitive?.doubleOrNull ?: 0.0
                val oy = probeObj["oy"]?.jsonPrimitive?.doubleOrNull ?: 0.0
                val vw = probeObj["vw"]?.jsonPrimitive?.doubleOrNull ?: 0.0
                if (cssX != null && cssY != null) {
                    val beforeGen = holder.generation
                    val beforeUrl = holder.url
                    val dispatched = withContext(Dispatchers.Main) {
                        val wv = holder.webView ?: return@withContext null
                        if (!wv.isAttachedToWindow) return@withContext null
                        if (wv.width <= 0 || wv.height <= 0) layoutHeadless(wv, DEFAULT_WIDTH, DEFAULT_HEIGHT)
                        val scale = if (vw > 0.0) {
                            wv.width.toDouble() / vw
                        } else {
                            @Suppress("DEPRECATION")
                            (wv.scale.takeIf { it > 0f } ?: wv.resources.displayMetrics.density).toDouble()
                        }
                        val vx = ((cssX - ox) * scale).toFloat().coerceIn(0f, (wv.width - 1).coerceAtLeast(0).toFloat())
                        val vy = ((cssY - oy) * scale).toFloat().coerceIn(0f, (wv.height - 1).coerceAtLeast(0).toFloat())
                        val downTime = SystemClock.uptimeMillis()
                        val down = MotionEvent.obtain(downTime, downTime, MotionEvent.ACTION_DOWN, vx, vy, 0).apply {
                            source = InputDevice.SOURCE_TOUCHSCREEN
                        }
                        wv.dispatchTouchEvent(down)
                        down.recycle()
                        Pair(downTime, vx to vy)
                    }
                    if (dispatched != null) {
                        delay(30)
                        withContext(Dispatchers.Main) {
                            val wv = holder.webView ?: return@withContext
                            val up = MotionEvent.obtain(
                                dispatched.first,
                                SystemClock.uptimeMillis(),
                                MotionEvent.ACTION_UP,
                                dispatched.second.first,
                                dispatched.second.second,
                                0,
                            ).apply {
                                source = InputDevice.SOURCE_TOUCHSCREEN
                            }
                            wv.dispatchTouchEvent(up)
                            up.recycle()
                        }
                        delay(350)
                        val hitNative = holder.pendingLoad != null ||
                            holder.loading ||
                            holder.generation != beforeGen ||
                            holder.url != beforeUrl ||
                            evalSync(holder, "Boolean(window.__ocLastClickHit)") == "true"
                        if (hitNative) {
                            awaitNavigationIfPending(holder, timeoutMs = 15_000)
                            withContext(Dispatchers.Main) { syncNavFlags(holder) }
                            if (holder.generation != beforeGen || holder.url != beforeUrl) {
                                runCatching { onStateDirty(holder.sessionID) }
                            }
                            return BrowserOutcomes.success(holder.snapshotTab().toJson())
                        }
                    }
                }
            }
        }
        return handleMouseJs(holder, ref, "click", opts)
    }

    private suspend fun handleMouseJs(holder: TabHolder, ref: String?, kind: String, opts: JsonObject): JsonObject {
        ref ?: return BrowserOutcomes.failure("operation_failed", "Missing ref.")
        return runDomAction(
            holder,
            "window.__ocAgent.mouseAction(${AgentBrowserProtocol.quoteJson(ref)}, ${AgentBrowserProtocol.quoteJson(kind)}, $opts);",
        )
    }

    private suspend fun handleFill(holder: TabHolder, action: JsonObject): JsonObject {
        val ref = action.str("ref") ?: return BrowserOutcomes.failure("operation_failed", "Missing ref.")
        val text = action.str("text") ?: ""
        return runDomAction(holder, "window.__ocAgent.fill(${AgentBrowserProtocol.quoteJson(ref)}, ${AgentBrowserProtocol.quoteJson(text)});")
    }

    private suspend fun handleFillForm(holder: TabHolder, action: JsonObject): JsonObject {
        val fields = action["fields"] ?: JsonArray(emptyList())
        return runDomAction(holder, "window.__ocAgent.fillForm($fields);")
    }

    private suspend fun handleSelect(holder: TabHolder, action: JsonObject): JsonObject {
        val ref = action.str("ref") ?: return BrowserOutcomes.failure("operation_failed", "Missing ref.")
        val values = action["values"] ?: JsonArray(emptyList())
        return runDomAction(holder, "window.__ocAgent.select(${AgentBrowserProtocol.quoteJson(ref)}, $values);")
    }

    private suspend fun handleCheck(holder: TabHolder, action: JsonObject): JsonObject {
        val ref = action.str("ref") ?: return BrowserOutcomes.failure("operation_failed", "Missing ref.")
        val checked = action.bool("checked") ?: true
        return runDomAction(holder, "window.__ocAgent.check(${AgentBrowserProtocol.quoteJson(ref)}, $checked);")
    }

    private suspend fun handleDrag(holder: TabHolder, action: JsonObject): JsonObject {
        val from = action.str("from") ?: return BrowserOutcomes.failure("operation_failed", "Missing from ref.")
        val to = action.str("to") ?: return BrowserOutcomes.failure("operation_failed", "Missing to ref.")
        return runDomAction(holder, "window.__ocAgent.drag(${AgentBrowserProtocol.quoteJson(from)}, ${AgentBrowserProtocol.quoteJson(to)});")
    }

    private suspend fun handlePress(holder: TabHolder, action: JsonObject): JsonObject {
        val rawKey = action.str("key") ?: return BrowserOutcomes.failure("operation_failed", "Missing key.")
        val lower = rawKey.lowercase()
        // Match desktop policy: refuse OS clipboard shortcuts.
        if (lower in setOf("control+c", "control+v", "control+x", "meta+c", "meta+v", "meta+x")) {
            return BrowserOutcomes.failure("operation_failed", "Clipboard shortcut '$rawKey' is refused. Use fill/evaluate.")
        }
        val parts = rawKey.split("+")
        val keyPart = parts.last()
        val ctrl = parts.any { it.equals("Control", true) || it.equals("Ctrl", true) }
        val alt = parts.any { it.equals("Alt", true) }
        val shift = parts.any { it.equals("Shift", true) }
        val meta = parts.any { it.equals("Meta", true) || it.equals("Cmd", true) }

        val keyCode = mapKeyCode(keyPart)
        withContext(Dispatchers.Main) {
            val wv = holder.webView ?: return@withContext
            if (keyCode != null && !ctrl && !meta && !alt) {
                var metaState = 0
                if (shift) metaState = metaState or KeyEvent.META_SHIFT_ON
                val now = SystemClock.uptimeMillis()
                wv.dispatchKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, keyCode, 0, metaState))
                wv.dispatchKeyEvent(KeyEvent(now, now + 10, KeyEvent.ACTION_UP, keyCode, 0, metaState))
            }
        }
        val jsKey = AgentBrowserProtocol.quoteJson(keyPart)
        evalSync(
            holder,
            """
            (() => {
              const target = document.activeElement || document.body || document.documentElement;
              if (!target) return { ok: true };
              const opts = { key: $jsKey, bubbles: true, cancelable: true, ctrlKey: $ctrl, altKey: $alt, shiftKey: $shift, metaKey: $meta };
              target.dispatchEvent(new KeyboardEvent("keydown", opts));
              if ($jsKey.length === 1 && !($ctrl || $alt || $meta) && (target.tagName === "INPUT" || target.tagName === "TEXTAREA")) {
                // Single char when native KeyEvent didn't handle
              }
              if ($jsKey === "Enter" && target.form && target.tagName === "INPUT") {
                if (typeof target.form.requestSubmit === "function") target.form.requestSubmit();
              }
              target.dispatchEvent(new KeyboardEvent("keyup", opts));
              return { ok: true };
            })();
            """.trimIndent(),
        )
        delay(80)
        awaitNavigationIfPending(holder, timeoutMs = 10_000)
        withContext(Dispatchers.Main) { syncNavFlags(holder) }
        return BrowserOutcomes.success(holder.snapshotTab().toJson())
    }

    private suspend fun handleScroll(holder: TabHolder, action: JsonObject): JsonObject {
        val dx = action["deltaX"]?.jsonPrimitive?.intOrNull ?: 0
        val dy = action["deltaY"]?.jsonPrimitive?.intOrNull ?: 0
        withContext(Dispatchers.Main) {
            holder.webView?.let { wv ->
                wv.evaluateJavascript("window.scrollBy($dx, $dy);", null)
            }
        }
        delay(60)
        return BrowserOutcomes.success(holder.snapshotTab().toJson())
    }

    private suspend fun handleWait(holder: TabHolder, action: JsonObject): JsonObject {
        val condition = action.str("condition") ?: "load"
        val text = action.str("text") ?: ""
        val timeoutMs = (action["timeoutMs"]?.jsonPrimitive?.intOrNull ?: 10_000).coerceIn(1, 30_000).toLong()

        if (condition == "load") {
            if (!holder.loading) return BrowserOutcomes.success(holder.snapshotTab().toJson())
            val pending = holder.pendingLoad
            if (pending != null) withTimeoutOrNull(timeoutMs) { pending.await() }
            return if (!holder.loading) {
                BrowserOutcomes.success(holder.snapshotTab().toJson())
            } else {
                BrowserOutcomes.failure("condition_unmet", "The page was still loading after $timeoutMs ms.")
            }
        }

        val deadline = System.currentTimeMillis() + timeoutMs
        val wantPresent = condition == "text"
        val quoted = AgentBrowserProtocol.quoteJson(text)
        while (true) {
            val foundRaw = evalSync(
                holder,
                "(() => { const t = (document.body?.innerText || document.documentElement?.innerText || ''); return t.includes($quoted); })();",
            )
            val present = foundRaw?.trim() == "true"
            if (present == wantPresent) {
                return BrowserOutcomes.success(holder.snapshotTab().toJson())
            }
            val remaining = deadline - System.currentTimeMillis()
            if (remaining <= 0) {
                val msg = if (wantPresent) "Text \"$text\" did not appear within $timeoutMs ms." else "Text \"$text\" was still on the page after $timeoutMs ms."
                return BrowserOutcomes.failure("condition_unmet", msg)
            }
            delay(minOf(150L, remaining))
        }
    }

    private suspend fun handleScreenshot(holder: TabHolder, action: JsonObject): JsonObject {
        val fullPage = action.bool("fullPage") ?: false
        val format = action.str("format") ?: "png"
        val quality = (action["quality"]?.jsonPrimitive?.intOrNull ?: 85).coerceIn(1, 100)
        val maxWidth = action["maxWidth"]?.jsonPrimitive?.intOrNull?.coerceIn(100, 4_000)
        val ref = action.str("ref")

        var cropRectCss: DoubleArray? = null
        if (ref != null) {
            val probe = evalSync(
                holder,
                "${AgentBrowserScripts.INSTRUMENTATION_SCRIPT}\nwindow.__ocAgent.locatePoint(${AgentBrowserProtocol.quoteJson(ref)});",
            ) ?: return BrowserOutcomes.failure("operation_failed", "Could not locate element $ref for screenshot.")
            val obj = AgentBrowserProtocol.json.parseToJsonElement(probe).jsonObject
            if (obj.bool("ok") != true) {
                return BrowserOutcomes.failure(obj.str("code") ?: "stale_ref", obj.str("message") ?: "Missing element $ref.")
            }
            val cx = obj["x"]?.jsonPrimitive?.doubleOrNull ?: 0.0
            val cy = obj["y"]?.jsonPrimitive?.doubleOrNull ?: 0.0
            val cw = obj["width"]?.jsonPrimitive?.doubleOrNull ?: 0.0
            val ch = obj["height"]?.jsonPrimitive?.doubleOrNull ?: 0.0
            cropRectCss = doubleArrayOf(cx - cw / 2.0, cy - ch / 2.0, cw, ch)
        }

        val captured = withContext(Dispatchers.Main) {
            val wv = holder.webView ?: return@withContext null
            ensureSlowDrawEnabled()
            if (wv.width <= 0 || wv.height <= 0) layoutHeadless(wv, DEFAULT_WIDTH, DEFAULT_HEIGHT)
            val width = wv.width.coerceAtLeast(DEFAULT_WIDTH)
            val originalHeight = wv.height.coerceAtLeast(DEFAULT_HEIGHT)
            @Suppress("DEPRECATION")
            val scale = wv.scale.takeIf { it > 0f } ?: wv.resources.displayMetrics.density
            val targetHeight = if (fullPage && cropRectCss == null) {
                val contentPx = (wv.contentHeight * scale).toInt().coerceAtLeast(originalHeight)
                val maxByPixels = (16_000_000 / width).coerceAtLeast(originalHeight)
                contentPx.coerceAtMost(minOf(16_384, maxByPixels))
            } else {
                originalHeight
            }
            if (fullPage && targetHeight != originalHeight) {
                layoutHeadless(wv, width, targetHeight)
            }
            val bmp = try {
                val raw = Bitmap.createBitmap(width, targetHeight, Bitmap.Config.ARGB_8888)
                val canvas = Canvas(raw)
                if (!fullPage) canvas.translate(-wv.scrollX.toFloat(), -wv.scrollY.toFloat())
                wv.draw(canvas)
                raw
            } finally {
                if (fullPage && targetHeight != originalHeight) {
                    layoutHeadless(wv, width, originalHeight)
                }
            }
            val cropped = if (cropRectCss != null) {
                val left = (cropRectCss[0] * scale).toInt().coerceIn(0, bmp.width - 1)
                val top = (cropRectCss[1] * scale).toInt().coerceIn(0, bmp.height - 1)
                val cw = (cropRectCss[2] * scale).toInt().coerceIn(1, bmp.width - left)
                val ch = (cropRectCss[3] * scale).toInt().coerceIn(1, bmp.height - top)
                val sub = Bitmap.createBitmap(bmp, left, top, cw, ch)
                bmp.recycle()
                sub
            } else {
                bmp
            }
            val finalBmp = if (maxWidth != null && cropped.width > maxWidth) {
                val scaledH = ((cropped.height.toDouble() / cropped.width) * maxWidth).toInt().coerceAtLeast(1)
                val scaled = Bitmap.createScaledBitmap(cropped, maxWidth, scaledH, true)
                cropped.recycle()
                scaled
            } else {
                cropped
            }
            compressUnderBudget(finalBmp, format, quality)
        } ?: return BrowserOutcomes.failure("operation_failed", "Could not capture screenshot bitmap.")

        val (bytes, actualFormat) = captured
        val mime = "image/$actualFormat"
        val fileID = AgentBrowserProtocol.newFileID()
        val ext = if (actualFormat == "jpeg") "jpg" else actualFormat
        val name = "screenshot-${holder.id.take(12)}.$ext"
        synchronized(holder.artifacts) {
            holder.artifacts[fileID] = ArtifactEntry(fileID, name, mime, bytes, "completed")
        }
        val wireFile = BrowserFileWire(id = fileID, name = name, mime = mime, data = bytes)
        return BrowserOutcomes.success(
            buildJsonObject { put("tab", holder.snapshotTab().toJson()) },
            files = listOf(wireFile),
        )
    }

    private fun compressUnderBudget(bitmap: Bitmap, requestedFormat: String, quality: Int): Pair<ByteArray, String> {
        try {
            val fmtEnum = when (requestedFormat) {
                "jpeg" -> Bitmap.CompressFormat.JPEG
                "webp" -> @Suppress("DEPRECATION") Bitmap.CompressFormat.WEBP
                else -> Bitmap.CompressFormat.PNG
            }
            val out = ByteArrayOutputStream()
            bitmap.compress(fmtEnum, quality, out)
            var bytes = out.toByteArray()
            if (bytes.size <= AgentBrowserProtocol.MAX_FILE_BYTES) {
                return bytes to requestedFormat
            }
            // Fall back to JPEG under 5 MiB limit if PNG exceeded budget.
            for (q in intArrayOf(82, 65, 45)) {
                out.reset()
                bitmap.compress(Bitmap.CompressFormat.JPEG, q, out)
                bytes = out.toByteArray()
                if (bytes.size <= AgentBrowserProtocol.MAX_FILE_BYTES) return bytes to "jpeg"
            }
            return bytes.copyOf(minOf(bytes.size, AgentBrowserProtocol.MAX_FILE_BYTES)) to "jpeg"
        } finally {
            bitmap.recycle()
        }
    }

    private suspend fun handleDialog(holder: TabHolder, action: JsonObject): JsonObject {
        val op = action.str("action") ?: "get"
        val promptText = action.str("promptText")
        return withContext(Dispatchers.Main) {
            val current = holder.pendingDialog
            when (op) {
                "get" -> BrowserOutcomes.success(
                    buildJsonObject {
                        put("tab", holder.snapshotTab().toJson())
                        put("dialog", current?.toJson() ?: JsonNull)
                    },
                )
                "accept" -> {
                    if (current != null) {
                        val jr = current.result
                        if (jr is JsPromptResult) jr.confirm(promptText ?: current.defaultValue) else jr.confirm()
                        holder.pendingDialog = null
                    }
                    BrowserOutcomes.success(
                        buildJsonObject {
                            put("tab", holder.snapshotTab().toJson())
                            put("dialog", JsonNull)
                        },
                    )
                }
                "dismiss" -> {
                    current?.result?.cancel()
                    holder.pendingDialog = null
                    BrowserOutcomes.success(
                        buildJsonObject {
                            put("tab", holder.snapshotTab().toJson())
                            put("dialog", JsonNull)
                        },
                    )
                }
                else -> BrowserOutcomes.failure("operation_failed", "Unknown dialog action '$op'.")
            }
        }
    }

    private suspend fun handleFilesUpload(
        holder: TabHolder,
        action: JsonObject,
        files: List<BrowserFileWire>,
        isDrop: Boolean,
    ): JsonObject {
        val ref = action.str("ref") ?: return BrowserOutcomes.failure("operation_failed", "Missing ref.")
        val jsFiles = buildJsonArray {
            for (f in files) {
                add(buildJsonObject {
                    put("name", f.name)
                    put("mime", f.mime)
                    put("b64", Base64.getEncoder().encodeToString(f.data))
                })
            }
        }
        return runDomAction(
            holder,
            "window.__ocAgent.uploadFiles(${AgentBrowserProtocol.quoteJson(ref)}, $isDrop, $jsFiles);",
        )
    }

    private fun handleFilesList(holder: TabHolder): JsonObject {
        val items = synchronized(holder.artifacts) {
            holder.artifacts.values.map { a ->
                buildJsonObject {
                    put("id", a.id)
                    put("name", AgentBrowserProtocol.clampShort(a.name))
                    put("mime", AgentBrowserProtocol.clampShort(a.mime))
                    put("bytes", a.bytes.size.coerceAtLeast(0))
                    put("state", a.state)
                }
            }
        }
        return BrowserOutcomes.success(
            buildJsonObject {
                put("tab", holder.snapshotTab().toJson())
                put("files", JsonArray(items))
            },
        )
    }

    private fun handleFilesGet(holder: TabHolder, action: JsonObject): JsonObject {
        val fileID = action.str("fileID")
            ?: return BrowserOutcomes.failure("operation_failed", "Missing fileID.")
        val entry = synchronized(holder.artifacts) { holder.artifacts[fileID] }
            ?: return BrowserOutcomes.failure("operation_failed", "File '$fileID' not found in this tab. Call browser.files.list({ tabID }).")
        if (entry.state != "completed") {
            return BrowserOutcomes.failure("operation_failed", "File '$fileID' is in state '${entry.state}'.")
        }
        val wire = BrowserFileWire(entry.id, entry.name, entry.mime, entry.bytes)
        return BrowserOutcomes.success(
            buildJsonObject { put("tab", holder.snapshotTab().toJson()) },
            files = listOf(wire),
        )
    }

    private fun handleConsole(holder: TabHolder, action: JsonObject): JsonObject {
        val minLevel = action.str("level") ?: "debug"
        val limit = (action["limit"]?.jsonPrimitive?.intOrNull ?: 100).coerceIn(1, 500)
        val minRank = CONSOLE_RANK[minLevel] ?: 0
        val (entries, truncated, dropped) = synchronized(holder.consoleEntries) {
            val filtered = holder.consoleEntries.filter { (CONSOLE_RANK[it.level] ?: 0) >= minRank }
            val sliced = filtered.takeLast(limit)
            Triple(sliced, filtered.size > sliced.size, holder.consoleDropped)
        }
        return BrowserOutcomes.success(
            buildJsonObject {
                put("tab", holder.snapshotTab().toJson())
                put("messages", JsonArray(entries.map { it.toJson() }))
                put("truncated", truncated)
                put("dropped", dropped)
            },
        )
    }

    private fun handleNetworkList(holder: TabHolder, action: JsonObject): JsonObject {
        val urlContains = action.str("urlContains")
        val resourceType = action.str("resourceType")
        val limit = (action["limit"]?.jsonPrimitive?.intOrNull ?: 100).coerceIn(1, 500)
        val (entries, truncated, dropped) = synchronized(holder.networkMap) {
            val filtered = holder.networkMap.values.filter { entry ->
                (urlContains == null || entry.url.contains(urlContains)) &&
                    (resourceType == null || entry.resourceType == resourceType)
            }
            val sliced = filtered.takeLast(limit)
            Triple(sliced, filtered.size > sliced.size, holder.networkDropped)
        }
        return BrowserOutcomes.success(
            buildJsonObject {
                put("tab", holder.snapshotTab().toJson())
                put("requests", JsonArray(entries.map { it.toSummaryJson() }))
                put("truncated", truncated)
                put("dropped", dropped)
            },
        )
    }

    private fun handleNetworkGet(holder: TabHolder, action: JsonObject): JsonObject {
        val id = action.str("id") ?: return BrowserOutcomes.failure("operation_failed", "Missing request id.")
        val includeBody = action.bool("includeBody") ?: false
        val includeResponseBody = action.bool("includeResponseBody") ?: false
        val maxBodyChars = (action["maxBodyChars"]?.jsonPrimitive?.intOrNull ?: 20_000).coerceIn(1, 20_000)

        val entry = synchronized(holder.networkMap) { holder.networkMap[id] }
            ?: return BrowserOutcomes.failure("operation_failed", "Request '$id' was not found or was evicted.")

        val reqBodyObj = if (!includeBody) {
            buildJsonObject { put("state", "notRequested") }
        } else if (entry.requestBody != null) {
            val truncated = entry.requestBody.length > maxBodyChars || entry.requestBodyTruncated
            buildJsonObject {
                put("state", "text")
                put("text", entry.requestBody.take(maxBodyChars))
                put("truncated", truncated)
            }
        } else {
            buildJsonObject { put("state", "empty") }
        }

        val respBodyObj = if (!includeBody && !includeResponseBody) {
            buildJsonObject { put("state", "notRequested") }
        } else if (entry.state == "pending") {
            buildJsonObject { put("state", "pending") }
        } else if (entry.responseBody != null) {
            val truncated = entry.responseBody.length > maxBodyChars || entry.responseBodyTruncated
            buildJsonObject {
                put("state", "text")
                put("text", entry.responseBody.take(maxBodyChars))
                put("truncated", truncated)
            }
        } else if (entry.resourceType in setOf("document", "stylesheet", "image", "script", "font")) {
            buildJsonObject {
                put("state", "unavailable")
                put("reason", "notCaptured")
            }
        } else {
            buildJsonObject { put("state", "empty") }
        }

        return BrowserOutcomes.success(
            buildJsonObject {
                put("tab", holder.snapshotTab().toJson())
                put("request", entry.toSummaryJson())
                put("requestHeaders", JsonArray(entry.requestHeaders.take(100).map { it.toJson() }))
                put("responseHeaders", JsonArray(entry.responseHeaders.take(100).map { it.toJson() }))
                put("headersTruncated", entry.requestHeaders.size > 100 || entry.responseHeaders.size > 100)
                put("requestBody", reqBodyObj)
                put("responseBody", respBodyObj)
            },
        )
    }

    private suspend fun runDomAction(holder: TabHolder, invocation: String): JsonObject {
        val beforeGen = holder.generation
        val beforeUrl = holder.url
        val raw = evalSync(holder, "${AgentBrowserScripts.INSTRUMENTATION_SCRIPT}\n$invocation")
            ?: return BrowserOutcomes.failure("operation_failed", "Page action did not return a response.")
        val obj = runCatching { AgentBrowserProtocol.json.parseToJsonElement(raw).jsonObject }.getOrNull()
            ?: return BrowserOutcomes.failure("operation_failed", "Malformed response from page action.")
        if (obj.bool("ok") != true) {
            return BrowserOutcomes.failure(
                obj.str("code") ?: "operation_failed",
                obj.str("message") ?: "Action failed.",
            )
        }
        delay(220)
        awaitNavigationIfPending(holder, timeoutMs = 15_000)
        withContext(Dispatchers.Main) { syncNavFlags(holder) }
        if (holder.generation != beforeGen || holder.url != beforeUrl) {
            runCatching { onStateDirty(holder.sessionID) }
        }
        return BrowserOutcomes.success(holder.snapshotTab().toJson())
    }

    private suspend fun evalSync(holder: TabHolder, script: String): String? =
        withContext(Dispatchers.Main) {
            val wv = holder.webView ?: return@withContext null
            suspendCancellableCoroutine { cont ->
                wv.evaluateJavascript(script) { value ->
                    if (!cont.isActive) return@evaluateJavascript
                    val decoded = if (value == null || value == "null") null else value
                    cont.resume(decoded)
                }
            }
        }

    private fun recordConsole(
        holder: TabHolder,
        level: String,
        rawText: String,
        url: String?,
        line: Int?,
        col: Int?,
    ) {
        val truncated = rawText.length > AgentBrowserProtocol.MAX_TEXT
        val text = AgentBrowserProtocol.clampText(rawText)
        val entry = BrowserConsoleEntry(
            id = "msg_${holder.consoleSeq.getAndIncrement()}",
            timestampMs = System.currentTimeMillis().toDouble(),
            level = level,
            text = text,
            textTruncated = truncated,
            sourceUrl = url?.takeIf { it.isNotBlank() },
            sourceLine = line?.coerceAtLeast(0),
            sourceColumn = col?.coerceAtLeast(0),
        )
        synchronized(holder.consoleEntries) {
            if (holder.consoleEntries.size >= AgentBrowserProtocol.MAX_DIAGNOSTICS) {
                holder.consoleEntries.removeAt(0)
                holder.consoleDropped += 1
            }
            holder.consoleEntries.add(entry)
        }
    }

    private fun recordNativeNetwork(
        holder: TabHolder,
        request: WebResourceRequest,
        statusCode: Int?,
        failure: String?,
    ) {
        val url = request.url?.toString() ?: return
        val id = "wv_${nextNetworkSeq.getAndIncrement()}"
        val resourceType = when {
            request.isForMainFrame -> "document"
            url.contains(".css", ignoreCase = true) -> "stylesheet"
            url.contains(".js", ignoreCase = true) -> "script"
            url.contains(".png", true) || url.contains(".jpg", true) || url.contains(".webp", true) || url.contains(".svg", true) -> "image"
            url.contains(".woff", true) || url.contains(".ttf", true) -> "font"
            else -> "other"
        }
        val headers = request.requestHeaders?.entries?.map { (k, v) -> BrowserHeaderWire(k, v) }.orEmpty()
        val entry = BrowserNetworkEntry(
            id = id,
            url = url,
            method = request.method ?: "GET",
            resourceType = resourceType,
            timestampMs = System.currentTimeMillis().toDouble(),
            state = if (failure != null) "failed" else "completed",
            statusCode = statusCode,
            durationMs = 0.0,
            failure = failure,
            requestHeaders = headers,
        )
        synchronized(holder.networkMap) {
            putNetworkEntryLocked(holder, entry)
        }
    }

    private fun putNetworkEntryLocked(holder: TabHolder, entry: BrowserNetworkEntry) {
        if (!holder.networkMap.containsKey(entry.id) && holder.networkMap.size >= AgentBrowserProtocol.MAX_DIAGNOSTICS) {
            val oldest = holder.networkMap.keys.firstOrNull()
            if (oldest != null) {
                holder.networkMap.remove(oldest)
                holder.networkDropped += 1
            }
        }
        holder.networkMap[entry.id] = entry
    }

    private fun captureDownloadAsync(holder: TabHolder, downloadUrl: String, mimeHint: String?) {
        ioScope.launch {
            val fileID = AgentBrowserProtocol.newFileID()
            val guessedName = downloadUrl.substringAfterLast('/').substringBefore('?').ifBlank { "download.bin" }
            val client = dependency(OpenCodeTransport).request
            val bytes = runCatching {
                client.newCall(Request.Builder().url(downloadUrl).get().build()).execute().use { resp ->
                    if (!resp.isSuccessful) return@use null
                    val raw = resp.body.bytes()
                    if (raw.size <= AgentBrowserProtocol.MAX_FILE_BYTES) raw else raw.copyOf(AgentBrowserProtocol.MAX_FILE_BYTES)
                }
            }.getOrNull()
            val entry = if (bytes != null) {
                ArtifactEntry(fileID, guessedName, mimeHint ?: "application/octet-stream", bytes, "completed")
            } else {
                ArtifactEntry(fileID, guessedName, mimeHint ?: "application/octet-stream", ByteArray(0), "failed")
            }
            synchronized(holder.artifacts) {
                holder.artifacts[fileID] = entry
            }
        }
    }

    private fun notifyStateChangedAsync(sessionID: String) {
        ioScope.launch {
            runCatching { onStateDirty(sessionID) }
                .onFailure { AppLog.app.info { "browser state push failed: ${it.message}" } }
        }
    }

    private inner class JsBridge(private val holder: TabHolder) {
        @JavascriptInterface
        fun resolveAsync(callId: String, payloadJson: String) {
            pendingAsync.remove(callId)?.complete(payloadJson)
        }

        @JavascriptInterface
        fun onConsoleEvent(payloadJson: String) {
            val obj = runCatching { AgentBrowserProtocol.json.parseToJsonElement(payloadJson).jsonObject }.getOrNull() ?: return
            recordConsole(
                holder = holder,
                level = obj.str("level") ?: "error",
                rawText = obj.str("text") ?: "",
                url = obj.str("url"),
                line = obj["line"]?.jsonPrimitive?.intOrNull,
                col = obj["col"]?.jsonPrimitive?.intOrNull,
            )
        }

        @JavascriptInterface
        fun onNetworkEvent(payloadJson: String) {
            val obj = runCatching { AgentBrowserProtocol.json.parseToJsonElement(payloadJson).jsonObject }.getOrNull() ?: return
            val id = obj.str("id") ?: return
            val reqBody = obj.str("requestBody")
            val respBody = obj.str("responseBody")
            val entry = BrowserNetworkEntry(
                id = id,
                url = obj.str("url") ?: "",
                method = obj.str("method") ?: "GET",
                resourceType = obj.str("resourceType") ?: "fetch",
                timestampMs = obj["timestampMs"]?.jsonPrimitive?.doubleOrNull ?: System.currentTimeMillis().toDouble(),
                state = obj.str("state") ?: "completed",
                statusCode = obj["statusCode"]?.jsonPrimitive?.intOrNull,
                durationMs = obj["durationMs"]?.jsonPrimitive?.doubleOrNull,
                failure = obj.str("failure"),
                requestHeaders = (obj["requestHeaders"] as? JsonArray)?.mapNotNull { h ->
                    val ho = h as? JsonObject ?: return@mapNotNull null
                    BrowserHeaderWire(ho.str("name") ?: return@mapNotNull null, ho.str("value") ?: "")
                }.orEmpty(),
                responseHeaders = (obj["responseHeaders"] as? JsonArray)?.mapNotNull { h ->
                    val ho = h as? JsonObject ?: return@mapNotNull null
                    BrowserHeaderWire(ho.str("name") ?: return@mapNotNull null, ho.str("value") ?: "")
                }.orEmpty(),
                requestBody = reqBody?.take(AgentBrowserProtocol.MAX_BODY_CHARS),
                requestBodyTruncated = (reqBody?.length ?: 0) > AgentBrowserProtocol.MAX_BODY_CHARS,
                responseBody = respBody?.take(AgentBrowserProtocol.MAX_BODY_CHARS),
                responseBodyTruncated = (respBody?.length ?: 0) > AgentBrowserProtocol.MAX_BODY_CHARS,
            )
            synchronized(holder.networkMap) {
                putNetworkEntryLocked(holder, entry)
            }
        }
    }

    private companion object {
        const val DEFAULT_WIDTH = 1080
        const val DEFAULT_HEIGHT = 1920

        val ALLOWED_SCHEMES = setOf("http", "https", "about", "data", "blob")

        val GENERATION_SENSITIVE_ACTIONS = setOf(
            "frames", "snapshot", "find", "click", "hover", "drag",
            "fill", "fill_form", "select", "check", "files.upload", "files.drop",
        )

        val UNSUPPORTED_ACTIONS = setOf(
            "trace.start", "trace.stop", "trace.analyze",
            "cpu.start", "cpu.stop", "cpu.analyze",
            "heap.snapshot", "heap.summary", "heap.query", "heap.object", "heap.compare",
            "lighthouse",
        )

        val CONSOLE_RANK = mapOf("debug" to 0, "info" to 1, "warning" to 2, "error" to 3)

        fun emptyObject() = JsonObject(emptyMap())

        fun mapKeyCode(name: String): Int? = when (name.lowercase()) {
            "enter", "return" -> KeyEvent.KEYCODE_ENTER
            "tab" -> KeyEvent.KEYCODE_TAB
            "escape", "esc" -> KeyEvent.KEYCODE_ESCAPE
            "backspace" -> KeyEvent.KEYCODE_DEL
            "delete" -> KeyEvent.KEYCODE_FORWARD_DEL
            "space", " " -> KeyEvent.KEYCODE_SPACE
            "arrowup", "up" -> KeyEvent.KEYCODE_DPAD_UP
            "arrowdown", "down" -> KeyEvent.KEYCODE_DPAD_DOWN
            "arrowleft", "left" -> KeyEvent.KEYCODE_DPAD_LEFT
            "arrowright", "right" -> KeyEvent.KEYCODE_DPAD_RIGHT
            "home" -> KeyEvent.KEYCODE_MOVE_HOME
            "end" -> KeyEvent.KEYCODE_MOVE_END
            "pageup" -> KeyEvent.KEYCODE_PAGE_UP
            "pagedown" -> KeyEvent.KEYCODE_PAGE_DOWN
            else -> null
        }

        fun JsonObject.str(key: String): String? =
            (this[key] as? JsonPrimitive)?.takeIf { it !is JsonNull }?.content

        fun JsonObject.bool(key: String): Boolean? =
            (this[key] as? JsonPrimitive)?.booleanOrNull
    }
}
