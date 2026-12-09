package ai.opencode.feature.media.browser.agent

import ai.opencode.core.dependencies.dependency
import ai.opencode.core.log.AppLog
import ai.opencode.server.LocalEngineHook
import ai.opencode.server.OpenCodeServer
import ai.opencode.server.OpenCodeTransport
import ai.opencode.server.ServerLinkClient
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import okhttp3.Call
import okhttp3.Callback
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.IOException
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Coordinates Android's `@opencode/plugin-browser` (`rpcID = "experimental.browser"`) attachment,
 * SSE control listener, RPC dispatch, and [AgentBrowserTabPool] execution for the active session.
 */
class AgentBrowserBridge private constructor() {
    companion object {
        val shared: AgentBrowserBridge by lazy { AgentBrowserBridge() }
        private val JSON_MEDIA = "application/json".toMediaType()
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mutex = Mutex()
    private val tabPool = AgentBrowserTabPool { sessionID ->
        val active = currentBinding
        if (active != null && active.sessionID == sessionID && active.attached.isCompleted) {
            pushState(active.routedServer, active.directory, sessionID, active.connectionID, tabPoolTabs(sessionID))
        }
    }

    @Volatile private var currentBinding: Binding? = null

    private fun tabPoolTabs(sessionID: String): BrowserState = tabPool.currentState(sessionID)

    private class Binding(
        val key: String,
        val server: OpenCodeServer,
        val directory: String,
        val sessionID: String,
        val connectionID: String = UUID.randomUUID().toString(),
    ) {
        @Volatile var routedServer: OpenCodeServer = server
        val attached = CompletableDeferred<Boolean>()
        val inFlight = ConcurrentHashMap<String, Job>()
        lateinit var job: Job
    }

    /** Updates attachment to track whichever persisted session is currently active in the UI. */
    fun focusSession(server: OpenCodeServer?, directory: String?, sessionID: String?) {
        scope.launch {
            if (server == null || directory.isNullOrBlank() || sessionID.isNullOrBlank()) {
                detachCurrent()
            } else {
                startOrReuseBinding(server, directory, sessionID)
            }
        }
    }

    /**
     * Ensures [sessionID] is attached to `experimental.browser` before sending a prompt/command,
     * waiting briefly for the server's `attached` handshake so step 1 has browser permissions.
     */
    suspend fun ensureAttached(server: OpenCodeServer, directory: String, sessionID: String) {
        if (directory.isBlank() || sessionID.isBlank()) return
        val binding = startOrReuseBinding(server, directory, sessionID)
        withTimeoutOrNull(3_000) { binding.attached.await() }
    }

    suspend fun detachCurrent() {
        val prev = mutex.withLock {
            val b = currentBinding
            currentBinding = null
            b
        }
        prev?.let { cancelBinding(it) }
    }

    private suspend fun startOrReuseBinding(
        server: OpenCodeServer,
        directory: String,
        sessionID: String,
    ): Binding {
        val key = "${server.persistenceID}|$directory|$sessionID"
        val prevToClose: Binding?
        val active: Binding
        mutex.withLock {
            val existing = currentBinding
            if (existing != null && existing.key == key && existing.job.isActive) {
                return existing
            }
            prevToClose = existing
            existing?.attached?.complete(false)
            existing?.job?.cancel()
            existing?.inFlight?.values?.forEach { it.cancel() }
            existing?.inFlight?.clear()

            val next = Binding(key = key, server = server, directory = directory, sessionID = sessionID)
            currentBinding = next
            active = next
        }
        if (prevToClose != null) tabPool.closeSession(prevToClose.sessionID)
        active.job = scope.launch { runBindingLoop(active) }
        return active
    }

    private suspend fun cancelBinding(binding: Binding) {
        binding.attached.complete(false)
        binding.job.cancel()
        binding.inFlight.values.forEach { it.cancel() }
        binding.inFlight.clear()
        tabPool.closeSession(binding.sessionID)
    }

    private suspend fun runBindingLoop(binding: Binding) {
        var backoffMs = 400L
        while (scope.isActive && currentBinding === binding) {
            var replaced = false
            var permanentUnsupported = false
            try {
                LocalEngineHook.prepare?.invoke(binding.server)
                val routed = dependency(ServerLinkClient).route(binding.server)
                binding.routedServer = routed

                coroutineScope {
                    val sseConnected = CompletableDeferred<Unit>()
                    val sseJob = launch {
                        listenControlEvents(binding, routed, sseConnected)
                    }
                    val ready = withTimeoutOrNull(5_000) { sseConnected.await() } != null
                    if (!ready) {
                        sseJob.cancel()
                        throw IOException("Timed out opening experimental.browser SSE stream")
                    }

                    val outcome = callAttach(binding, routed)
                    when (outcome) {
                        AttachOutcome.Replaced -> replaced = true
                        AttachOutcome.Unsupported -> permanentUnsupported = true
                        AttachOutcome.Closed -> Unit
                    }
                    sseJob.cancel()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (error: Exception) {
                AppLog.network.info { "browser bridge (${binding.sessionID}): ${error.javaClass.simpleName}: ${error.message}" }
            }

            if (replaced || permanentUnsupported || currentBinding !== binding) {
                binding.attached.complete(false)
                break
            }
            delay(backoffMs)
            backoffMs = (backoffMs * 2).coerceAtMost(5_000L)
        }
    }

    private enum class AttachOutcome { Closed, Replaced, Unsupported }

    private suspend fun listenControlEvents(
        binding: Binding,
        server: OpenCodeServer,
        sseConnected: CompletableDeferred<Unit>,
    ) {
        val url = server.endpoint(
            "/api/event",
            listOf("types" to "rpc.experimental.browser.control"),
        ) ?: throw IOException("Invalid event URL")

        val builder = Request.Builder()
            .url(url)
            .header("Accept", "text/event-stream")
        server.authorize(builder)

        val streamClient = dependency(OpenCodeTransport).eventStream.newBuilder()
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .build()

        val call = streamClient.newCall(builder.build())
        withContext(Dispatchers.IO) {
            executeCancellable(call) { response ->
                if (!response.isSuccessful) {
                    throw IOException("Event stream HTTP ${response.code}")
                }
                val source = response.body.source()
                while (scope.isActive && currentBinding === binding) {
                    val line = source.readUtf8Line() ?: break
                    if (!line.startsWith("data:")) continue
                    val payload = line.substring(5).trim()
                    if (payload.isEmpty()) continue
                    val obj = runCatching { AgentBrowserProtocol.json.parseToJsonElement(payload).jsonObject }.getOrNull()
                        ?: continue
                    val eventType = obj["type"]?.jsonPrimitive?.content ?: continue
                    if (eventType == "server.connected") {
                        sseConnected.complete(Unit)
                        continue
                    }
                    if (eventType != "rpc.experimental.browser.control") continue
                    val data = obj["data"] as? JsonObject ?: continue
                    val frame = BrowserControlFrame.fromControlData(data) ?: continue
                    if (frame.connectionID != binding.connectionID) continue
                    handleControlFrame(binding, frame)
                }
            }
        }
    }

    private fun handleControlFrame(binding: Binding, frame: BrowserControlFrame) {
        when (frame) {
            is BrowserControlFrame.Attached -> {
                AppLog.app.notice { "Browser bridge attached to session=${binding.sessionID} conn=${binding.connectionID}" }
                scope.launch {
                    runCatching {
                        pushState(
                            binding.routedServer,
                            binding.directory,
                            binding.sessionID,
                            binding.connectionID,
                            tabPool.currentState(binding.sessionID),
                        )
                    }
                    binding.attached.complete(true)
                }
            }
            is BrowserControlFrame.Command -> {
                val job = scope.launch {
                    executeCommandRequest(binding, frame.requestID)
                }
                binding.inFlight[frame.requestID] = job
                job.invokeOnCompletion { binding.inFlight.remove(frame.requestID, job) }
            }
            is BrowserControlFrame.Cancel -> {
                binding.inFlight.remove(frame.requestID)?.cancel()
            }
        }
    }

    private suspend fun executeCommandRequest(binding: Binding, requestID: String) {
        val input = buildJsonObject {
            put("sessionID", binding.sessionID)
            put("connectionID", binding.connectionID)
            put("requestID", requestID)
        }
        val cmdObj = try {
            callRpc(binding.routedServer, binding.directory, "command", input)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            AppLog.app.info { "browser command fetch failed req=$requestID: ${error.message}" }
            return
        }
        val outputObj = cmdObj["output"] as? JsonObject ?: run {
            postResult(
                binding,
                requestID,
                BrowserOutcomes.failure("operation_failed", "Server returned empty browser command payload."),
            )
            return
        }
        val cmd = BrowserCommandWire.fromJson(outputObj)
        val outcome = try {
            tabPool.execute(
                sessionID = binding.sessionID,
                server = binding.routedServer,
                directory = binding.directory,
                cmd = cmd,
                publishState = { st ->
                    pushState(binding.routedServer, binding.directory, binding.sessionID, binding.connectionID, st)
                },
            )
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            AppLog.app.error { "browser command '${cmd.type}' failed: ${error.message}" }
            BrowserOutcomes.failure("operation_failed", error.message ?: "Browser action failed.")
        }
        postResult(binding, requestID, outcome)
    }

    private suspend fun postResult(binding: Binding, requestID: String, outcome: JsonObject) {
        val input = buildJsonObject {
            put("sessionID", binding.sessionID)
            put("connectionID", binding.connectionID)
            put("requestID", requestID)
            put("outcome", outcome)
        }
        runCatching {
            callRpc(binding.routedServer, binding.directory, "result", input)
        }.onFailure {
            AppLog.app.info { "browser result post failed req=$requestID: ${it.message}" }
        }
    }

    private suspend fun callAttach(binding: Binding, server: OpenCodeServer): AttachOutcome {
        val url = server.endpoint(
            "/api/rpc/${AgentBrowserProtocol.RPC_ID}/attach",
            listOf("location[directory]" to binding.directory),
        ) ?: return AttachOutcome.Closed

        val payload = buildJsonObject {
            put("input", buildJsonObject {
                put("sessionID", binding.sessionID)
                put("connectionID", binding.connectionID)
                put("version", AgentBrowserProtocol.VERSION)
            })
        }.toString()

        val builder = Request.Builder()
            .url(url)
            .post(payload.toRequestBody(JSON_MEDIA))
            .header("Accept", "application/json")
        server.authorize(builder)

        val attachClient: OkHttpClient = dependency(OpenCodeTransport).longPoll.newBuilder()
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .build()

        val (code, body) = executeForString(attachClient.newCall(builder.build()))
        if (code == 404 || code == 400 || code == 501 || code == 405) {
            return AttachOutcome.Unsupported
        }
        if (code !in 200..299) {
            throw IOException("attach HTTP $code: ${body.take(200)}")
        }
        val out = runCatching {
            AgentBrowserProtocol.json.parseToJsonElement(body).jsonObject["output"]?.jsonPrimitive?.content
        }.getOrNull()
        return if (out == "replaced") AttachOutcome.Replaced else AttachOutcome.Closed
    }

    private suspend fun pushState(
        server: OpenCodeServer,
        directory: String,
        sessionID: String,
        connectionID: String,
        state: BrowserState,
    ) {
        val input = buildJsonObject {
            put("sessionID", sessionID)
            put("connectionID", connectionID)
            put("state", state.toJson())
        }
        callRpc(server, directory, "state", input)
    }

    private suspend fun callRpc(
        server: OpenCodeServer,
        directory: String,
        method: String,
        input: JsonObject,
    ): JsonObject {
        val url = server.endpoint(
            "/api/rpc/${AgentBrowserProtocol.RPC_ID}/$method",
            listOf("location[directory]" to directory),
        ) ?: throw IOException("Invalid RPC URL for $method")

        val body = buildJsonObject { put("input", input) }.toString()
        val builder = Request.Builder()
            .url(url)
            .post(body.toRequestBody(JSON_MEDIA))
            .header("Accept", "application/json")
        server.authorize(builder)

        val client = dependency(OpenCodeTransport).request
        val (code, respBody) = executeForString(client.newCall(builder.build()))
        if (code !in 200..299) {
            throw IOException("RPC $method HTTP $code: ${respBody.take(300)}")
        }
        if (respBody.isBlank()) return JsonObject(emptyMap())
        val parsed = runCatching { AgentBrowserProtocol.json.parseToJsonElement(respBody) }.getOrNull()
        return (parsed as? JsonObject) ?: JsonObject(emptyMap())
    }

    private suspend fun executeForString(call: Call): Pair<Int, String> =
        suspendCancellableCoroutine { cont ->
            cont.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    response.use { resp ->
                        val str = runCatching { resp.body.string() }.getOrElse { "" }
                        if (cont.isActive) cont.resume(resp.code to str)
                    }
                }
            })
        }

    private suspend fun executeCancellable(call: Call, block: (Response) -> Unit) =
        suspendCancellableCoroutine { cont ->
            cont.invokeOnCancellation { call.cancel() }
            call.enqueue(object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    try {
                        response.use(block)
                        if (cont.isActive) cont.resume(Unit)
                    } catch (t: Throwable) {
                        if (cont.isActive) cont.resumeWithException(t)
                    }
                }
            })
        }
}
