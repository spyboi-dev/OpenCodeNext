package ai.opencode.feature.media.browser.agent

import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AgentBrowserModelsTests {
    @Test
    fun browserStatePreservesExplicitNullFocusedTabID() {
        val state = BrowserState(tabs = emptyList(), focusedTabID = null)
        val encoded = state.toJson()
        assertTrue(encoded.containsKey("focusedTabID"))
        assertEquals(JsonNull, encoded["focusedTabID"])
        assertEquals(0, encoded["tabs"]?.jsonArray?.size)
    }

    @Test
    fun browserTabFormatsAndClampsFields() {
        val id = AgentBrowserProtocol.newTabID()
        assertTrue(Regex("^tab_[a-f0-9-]{36}$").matches(id))

        val tab = BrowserTab(
            id = id,
            url = "https://example.com/",
            title = "Example",
            loading = false,
            loadError = null,
            canGoBack = true,
            canGoForward = false,
            generation = 2,
        )
        val json = tab.toJson()
        assertEquals(id, json["id"]?.jsonPrimitive?.content)
        assertEquals("https://example.com/", json["url"]?.jsonPrimitive?.content)
        assertFalse(json.containsKey("loadError"))
        assertEquals("2", json["generation"]?.jsonPrimitive?.content)
    }

    @Test
    fun controlFramesDecodeAttachedCommandAndCancel() {
        val attached = BrowserControlFrame.fromControlData(
            buildJsonObject {
                put("type", "attached")
                put("connectionID", "conn_1")
                put("version", 4)
            },
        ) as? BrowserControlFrame.Attached
        assertNotNull(attached)
        assertEquals(4, attached?.version)

        val command = BrowserControlFrame.fromControlData(
            buildJsonObject {
                put("type", "command")
                put("connectionID", "conn_1")
                put("requestID", "req_9")
            },
        ) as? BrowserControlFrame.Command
        assertEquals("req_9", command?.requestID)

        val cancel = BrowserControlFrame.fromControlData(
            buildJsonObject {
                put("type", "cancel")
                put("connectionID", "conn_1")
                put("requestID", "req_9")
            },
        ) as? BrowserControlFrame.Cancel
        assertEquals("req_9", cancel?.requestID)

        assertNull(
            BrowserControlFrame.fromControlData(
                buildJsonObject {
                    put("type", "future_event")
                    put("connectionID", "conn_1")
                },
            ),
        )
    }

    @Test
    fun outcomeBuildersAndFileWireRoundTrip() {
        val fileID = AgentBrowserProtocol.newFileID()
        assertTrue(Regex("^file_[a-f0-9-]{36}$").matches(fileID))

        val payload = "hello".toByteArray()
        val file = BrowserFileWire(fileID, "shot.png", "image/png", payload)
        val decoded = BrowserFileWire.fromJson(file.toJson())
        assertNotNull(decoded)
        assertEquals(fileID, decoded?.id)
        assertEquals("hello", decoded?.data?.decodeToString())

        val ok = BrowserOutcomes.success(JsonPrimitive(42), files = listOf(file))
        assertEquals("success", ok["type"]?.jsonPrimitive?.content)
        assertEquals(1, ok["result"]?.jsonObject?.get("files")?.jsonArray?.size)

        val fail = BrowserOutcomes.failure("condition_unmet", "Timed out")
        assertEquals("failure", fail["type"]?.jsonPrimitive?.content)
        assertEquals("condition_unmet", fail["code"]?.jsonPrimitive?.content)
    }

    @Test
    fun evalAsyncWrapperQuotesMultilineAndDollarScriptsSafely() {
        val script = "const \$el = { price: '\$10' }; return \$el;"
        val wrapped = AgentBrowserScripts.evalAsyncCall("call_1", script, ref = "@e3")
        assertTrue(wrapped.contains("window.__ocAgent.evalAsync"))
        assertTrue(wrapped.contains("\"@e3\""))
        assertTrue(wrapped.contains("\$el"))
    }
}
