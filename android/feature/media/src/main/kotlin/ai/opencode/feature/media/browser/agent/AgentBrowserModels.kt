package ai.opencode.feature.media.browser.agent

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.util.Base64
import java.util.UUID

/**
 * Wire models and bounded serialization helpers matching `@opencode/plugin-browser/src/rpc.ts`
 * (`rpcID = "experimental.browser"`, attachment protocol `version = 4`).
 */
internal object AgentBrowserProtocol {
    const val RPC_ID = "experimental.browser"
    const val VERSION = 4
    const val MAX_TEXT = 100_000
    const val MAX_SHORT = 2_048
    const val MAX_URL = 16_384
    const val MAX_FILE_BYTES = 5 * 1024 * 1024
    const val MAX_DIAGNOSTICS = 500
    const val MAX_BODY_CHARS = 20_000

    val json = Json {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
    }

    fun newTabID(): String = "tab_${UUID.randomUUID().toString().lowercase()}"
    fun newFileID(): String = "file_${UUID.randomUUID().toString().lowercase()}"

    fun clampShort(value: String): String = value.take(MAX_SHORT)
    fun clampUrl(value: String): String = value.take(MAX_URL)
    fun clampText(value: String): String = value.take(MAX_TEXT)
    fun quoteJson(value: String): String = json.encodeToString(JsonPrimitive.serializer(), JsonPrimitive(value))
}

internal data class BrowserTab(
    val id: String,
    val url: String,
    val title: String,
    val loading: Boolean,
    val loadError: String? = null,
    val canGoBack: Boolean = false,
    val canGoForward: Boolean = false,
    val generation: Int = 0,
) {
    fun toJson(): JsonObject = buildJsonObject {
        put("id", id)
        put("url", AgentBrowserProtocol.clampUrl(url))
        put("title", AgentBrowserProtocol.clampShort(title))
        put("loading", loading)
        loadError?.takeIf { it.isNotEmpty() }?.let { put("loadError", AgentBrowserProtocol.clampShort(it)) }
        put("canGoBack", canGoBack)
        put("canGoForward", canGoForward)
        put("generation", generation.coerceAtLeast(0))
    }
}

internal data class BrowserState(
    val tabs: List<BrowserTab>,
    val focusedTabID: String?,
) {
    fun toJson(): JsonObject = buildJsonObject {
        put("tabs", buildJsonArray { tabs.forEach { add(it.toJson()) } })
        if (focusedTabID != null) put("focusedTabID", focusedTabID) else put("focusedTabID", JsonNull)
    }
}

internal data class BrowserFileWire(
    val id: String,
    val name: String,
    val mime: String,
    val data: ByteArray,
) {
    fun toJson(): JsonObject = buildJsonObject {
        put("id", id)
        put("name", AgentBrowserProtocol.clampShort(name))
        put("mime", AgentBrowserProtocol.clampShort(mime))
        put("data", Base64.getEncoder().encodeToString(data))
    }

    fun toInfoJson(state: String = "completed"): JsonObject = buildJsonObject {
        put("id", id)
        put("name", AgentBrowserProtocol.clampShort(name))
        put("mime", AgentBrowserProtocol.clampShort(mime))
        put("bytes", data.size.coerceAtLeast(0))
        put("state", state)
    }

    companion object {
        fun fromJson(obj: JsonObject): BrowserFileWire? {
            val id = obj["id"]?.jsonPrimitive?.content ?: return null
            val name = obj["name"]?.jsonPrimitive?.content ?: return null
            val mime = obj["mime"]?.jsonPrimitive?.content ?: "application/octet-stream"
            val b64 = obj["data"]?.jsonPrimitive?.content ?: return null
            val bytes = runCatching { Base64.getDecoder().decode(b64) }.getOrNull() ?: return null
            return BrowserFileWire(id = id, name = name, mime = mime, data = bytes)
        }
    }
}

internal data class BrowserHeaderWire(val name: String, val value: String) {
    fun toJson(): JsonObject = buildJsonObject {
        put("name", AgentBrowserProtocol.clampShort(name))
        put("value", AgentBrowserProtocol.clampText(value))
    }
}

internal data class BrowserConsoleEntry(
    val id: String,
    val timestampMs: Double,
    val level: String,
    val text: String,
    val textTruncated: Boolean,
    val sourceUrl: String? = null,
    val sourceLine: Int? = null,
    val sourceColumn: Int? = null,
) {
    fun toJson(): JsonObject = buildJsonObject {
        put("id", AgentBrowserProtocol.clampShort(id))
        put("timestampMs", timestampMs)
        put("level", level)
        put("text", AgentBrowserProtocol.clampText(text))
        put("textTruncated", textTruncated)
        if (sourceUrl != null) {
            put("source", buildJsonObject {
                put("url", AgentBrowserProtocol.clampText(sourceUrl))
                put("line", (sourceLine ?: 0).coerceAtLeast(0))
                put("column", (sourceColumn ?: 0).coerceAtLeast(0))
            })
        }
    }
}

internal data class BrowserNetworkEntry(
    val id: String,
    val url: String,
    val method: String,
    val resourceType: String,
    val timestampMs: Double,
    val state: String,
    val statusCode: Int? = null,
    val durationMs: Double? = null,
    val failure: String? = null,
    val requestHeaders: List<BrowserHeaderWire> = emptyList(),
    val responseHeaders: List<BrowserHeaderWire> = emptyList(),
    val requestBody: String? = null,
    val requestBodyTruncated: Boolean = false,
    val responseBody: String? = null,
    val responseBodyTruncated: Boolean = false,
) {
    fun toSummaryJson(): JsonObject = buildJsonObject {
        put("id", AgentBrowserProtocol.clampShort(id))
        put("url", AgentBrowserProtocol.clampText(url))
        put("method", AgentBrowserProtocol.clampShort(method))
        put("resourceType", resourceType)
        put("timestampMs", timestampMs)
        statusCode?.let { put("statusCode", it.coerceAtLeast(0)) }
        put("state", state)
        when (state) {
            "completed" -> put("durationMs", (durationMs ?: 0.0).coerceAtLeast(0.0))
            "failed" -> {
                put("durationMs", (durationMs ?: 0.0).coerceAtLeast(0.0))
                put("failure", AgentBrowserProtocol.clampShort(failure ?: "Failed"))
            }
        }
    }
}

internal data class BrowserCommandWire(
    val action: JsonObject,
    val generation: Int?,
    val files: List<BrowserFileWire>,
    val inspect: Boolean,
) {
    val type: String get() = action["type"]?.jsonPrimitive?.content ?: ""
    val tabID: String? get() = action["tabID"]?.jsonPrimitive?.content

    companion object {
        fun fromJson(obj: JsonObject): BrowserCommandWire {
            val action = obj["action"]?.jsonObject ?: JsonObject(emptyMap())
            val generation = obj["generation"]?.jsonPrimitive?.intOrNull
            val files = (obj["files"] as? JsonArray)?.mapNotNull { el ->
                (el as? JsonObject)?.let(BrowserFileWire::fromJson)
            }.orEmpty()
            val inspect = obj["inspect"]?.jsonPrimitive?.booleanOrNull ?: false
            return BrowserCommandWire(action = action, generation = generation, files = files, inspect = inspect)
        }
    }
}

internal sealed interface BrowserControlFrame {
    val connectionID: String

    data class Attached(override val connectionID: String, val version: Int) : BrowserControlFrame
    data class Command(override val connectionID: String, val requestID: String) : BrowserControlFrame
    data class Cancel(override val connectionID: String, val requestID: String) : BrowserControlFrame

    companion object {
        fun fromControlData(data: JsonObject): BrowserControlFrame? {
            val type = data["type"]?.jsonPrimitive?.content ?: return null
            val connectionID = data["connectionID"]?.jsonPrimitive?.content ?: return null
            return when (type) {
                "attached" -> Attached(connectionID, data["version"]?.jsonPrimitive?.intOrNull ?: 0)
                "command" -> data["requestID"]?.jsonPrimitive?.content?.let { Command(connectionID, it) }
                "cancel" -> data["requestID"]?.jsonPrimitive?.content?.let { Cancel(connectionID, it) }
                else -> null
            }
        }
    }
}

internal object BrowserOutcomes {
    fun success(value: JsonElement, files: List<BrowserFileWire> = emptyList()): JsonObject = buildJsonObject {
        put("type", "success")
        put("result", buildJsonObject {
            put("value", value)
            put("files", buildJsonArray { files.forEach { add(it.toJson()) } })
        })
    }

    fun failure(code: String, message: String): JsonObject = buildJsonObject {
        put("type", "failure")
        put("code", AgentBrowserProtocol.clampShort(code))
        put("message", AgentBrowserProtocol.clampShort(message))
    }
}
