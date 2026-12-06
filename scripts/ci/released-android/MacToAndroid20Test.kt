package com.raisecaterror.meowdisplay.core

import com.raisecaterror.meowdisplay.core.clipboard.ClipboardWire
import com.raisecaterror.meowdisplay.core.clipboard.MacClipState
import com.raisecaterror.meowdisplay.core.remote.RemoteEndpointsWire
import com.raisecaterror.meowdisplay.core.session.HelloFields
import com.raisecaterror.meowdisplay.core.session.InMemorySessionPolicyStore
import com.raisecaterror.meowdisplay.core.session.InputWireState
import com.raisecaterror.meowdisplay.core.session.MaxFPSPreference
import com.raisecaterror.meowdisplay.core.session.MediaLink
import com.raisecaterror.meowdisplay.core.session.ReceiverMessages
import com.raisecaterror.meowdisplay.core.session.ReceiverSession
import com.raisecaterror.meowdisplay.core.session.SenderMessage
import com.raisecaterror.meowdisplay.core.session.SessionEvent
import com.raisecaterror.meowdisplay.core.session.StreamSettings
import com.raisecaterror.meowdisplay.core.session.StreamSettingsWire
import com.raisecaterror.meowdisplay.core.session.WireProtocol
import com.raisecaterror.meowdisplay.core.workspace.RemoteFilesReply
import com.raisecaterror.meowdisplay.core.workspace.RemoteFilesWire
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Not part of the Android app. CI (the `android` job in .github/workflows/tests.yml) copies this
 * file into the released Android 2.0 core it extracts from tag v2.0.0, so it compiles and runs
 * against exactly what Google Play serves. It never changes AndroidReceiver/.
 *
 * What today's Mac sends this receiver, recorded from a real MacSender by
 * MacTests/AndroidReceiverCompatibilityTests.swift (fixtures/receiver-protocol/mac-to-android-2.0.json):
 * every message must parse, the handshake must never ask this receiver to update, and the
 * session must take the messages that drive it (the invitation, Allow Input, video, lock) the
 * way the Mac meant them.
 */
class MacToAndroid20Test {
    private val fixture: JsonObject by lazy {
        val dir = requireNotNull(System.getProperty("meow.fixtures")) { "meow.fixtures not set" }
        Json.parseToJsonElement(File(dir, "mac-to-android-2.0.json").readText()).jsonObject
    }

    private fun step(name: String): List<JsonObject> =
        fixture.getValue("steps").jsonArray.map { it.jsonObject }
            .single { it.getValue("step").jsonPrimitive.content == name }
            .getValue("messages").jsonArray.map { it.jsonObject }

    private val messages: List<JsonObject>
        get() = fixture.getValue("steps").jsonArray.flatMap { it.jsonObject.getValue("messages").jsonArray.map { m -> m.jsonObject } }

    private fun JsonObject.type() = getValue("type").jsonPrimitive.content

    @Test
    fun theRecordedHelloIsTheOneThisReceiverSends() {
        val hello = ReceiverMessages.hello(
            HelloFields(1080, 2400, 2.75, ANDROID_ID, maxFPS = 120, windowWorkspace = 1, remoteEndpoints = true),
        )
        assertEquals(hello, fixture.getValue("hello").jsonObject)
    }

    @Test
    fun everyMessageTheMacSendsParses() {
        assertTrue("the recording is not empty", messages.size >= 10)
        val unknown = mutableSetOf<String>()
        for (message in messages) {
            val text = message.toString()
            val parsed = SenderMessage.parse(text)
            assertNotNull("Android 2.0 drops ${message.type()}: $text", parsed)
            // 2.0's session hands types it has no case for to StreamSettingsWire; what that does
            // not take either goes to the app as a Control event, which 2.0 ignores.
            if (parsed is SenderMessage.Other && parsed.type !in APP_ROUTED) {
                if (StreamSettingsWire.parse(parsed.type, parsed.body) == null) unknown += message.type()
            }
            if (parsed is SenderMessage.RemoteEndpoints) {
                val report = RemoteEndpointsWire.decode(parsed.frame)
                assertNotNull("remoteEndpoints frame: $text", report)
            }
        }
        // Types 2.0 does not handle are ignored by design (additive protocol); any new one, or a
        // settings message 2.0 can no longer read, must be looked at and listed here on purpose.
        assertEquals(IGNORED_BY_20, unknown)
    }

    @Test
    fun theHandshakeNeverAsksThisReceiverToUpdate() {
        val welcome = step("hello").map { SenderMessage.parse(it.toString()) }.filterIsInstance<SenderMessage.Welcome>().single()
        assertTrue("min ${welcome.min} <= ${WireProtocol.VERSION}", welcome.min <= WireProtocol.VERSION)
        assertTrue(welcome.pv >= welcome.min)
        assertFalse(messages.any { it.type() == "updateRequired" })
    }

    @Test
    fun theSessionTakesTheMessagesTheWayTheMacMeantThem() {
        val events = mutableListOf<SessionEvent>()
        val session = ReceiverSession(
            InMemorySessionPolicyStore(), { mapOf(MAC to byteArrayOf(1)) },
            { HelloFields(1080, 2400, 2.75, ANDROID_ID, maxFPS = 120, windowWorkspace = 1, remoteEndpoints = true) },
            { events += it }, { 1_000_000L },
        )
        val link = Link(MAC)
        assertTrue(session.adopt(link))
        // What each recorded step made this receiver do.
        val byStep = linkedMapOf<String, List<SessionEvent>>()
        val settingsAfter = linkedMapOf<String, StreamSettings>()
        for (entry in fixture.getValue("steps").jsonArray.map { it.jsonObject }) {
            val name = entry.getValue("step").jsonPrimitive.content
            val before = events.size
            for (message in entry.getValue("messages").jsonArray.map { it.jsonObject }) {
                session.onFrame(link, message.toString().toByteArray())
            }
            val produced = events.drop(before)
            produced.filterIsInstance<SessionEvent.Disconnected>().firstOrNull()?.let {
                throw AssertionError("step $name ended the session: ${it.reason}")
            }
            byStep[name] = produced
            settingsAfter[name] = session.streamSettings.value
        }
        assertFalse("the link stays open", link.closed)
        val welcome = step("hello").first { it.type() == "welcome" }
        assertEquals(welcome.getValue("pv").jsonPrimitive.content.toInt(), session.senderProtocolVersion)
        assertTrue("the Mac's invitation is taken", session.isAdmitted)

        fun input(name: String) = byStep.getValue(name).filterIsInstance<SessionEvent.InputState>().map { it.state to it.allowed }
        fun video(name: String) = byStep.getValue(name).filterIsInstance<SessionEvent.VideoState>().map { it.enabled }
        fun resets(name: String) = byStep.getValue(name).count { it is SessionEvent.InputReset }

        assertEquals(listOf(InputWireState.Requesting to false), input("input requested"))
        assertEquals(listOf(InputWireState.Allowed to true), input("input granted"))
        // Android 2.0 has no macLockState: the lock reaches it as input reset and video off.
        assertEquals(1, resets("Mac locked"))
        assertEquals(listOf(false), video("Mac locked"))
        assertEquals(listOf(true), video("Mac unlocked"))
        assertEquals(1, resets("input revoked"))
        assertEquals(listOf(InputWireState.Off to false), input("input revoked"))
        assertEquals(listOf(false), video("video off"))
        assertEquals(listOf(true), video("video on"))
        fun audio(name: String) = byStep.getValue(name).filterIsInstance<SessionEvent.AudioState>().map { it.enabled }
        assertEquals(listOf(false), audio("audio off"))
        assertEquals(listOf(true), audio("audio on"))
        // The Mac's answer to 2.0's own Max Frame Rate request lands in 2.0's settings as asked.
        assertEquals(MaxFPSPreference(enabled = true, maxFPS = 60), settingsAfter.getValue("max FPS 60").maxFPS)
        assertFalse(session.inputAllowed)
    }

    /** Remote Finder and the clipboard: what 2.0's app reads them with, as the Mac meant them. */
    @Test
    fun filesAndClipboardAnswersReadTheWayTheMacMeantThem() {
        fun files(name: String) = step(name).filter { it.type() == RemoteFilesWire.REPLY }
            .map { requireNotNull(RemoteFilesReply.parse(it)) { "Android 2.0 drops a files answer: $it" } }
        assertEquals(listOf(Triple("state", false, "off")), files("files off").map { Triple(it.op, it.ok, it.error) })
        assertEquals(listOf("state" to "asking"), files("files asking").map { it.op to it.state })
        assertEquals(listOf("state" to "denied"), files("files declined").map { it.op to it.state })
        assertEquals(listOf(Triple("list", false, "denied")), files("files list declined").map { Triple(it.op, it.ok, it.error) })
        val clip = step("clipboard join").filter { it.type() == ClipboardWire.TYPE }
        assertEquals(listOf("state"), clip.map { it.getValue("op").jsonPrimitive.content })
        assertEquals(listOf("off"), clip.map { it.getValue("state").jsonPrimitive.content })
        // 2.0 reads a state it doesn't know as Off: every state the Mac sends must be one it knows.
        for (m in messages.filter { it.type() == ClipboardWire.TYPE && it["op"]?.jsonPrimitive?.content == "state" }) {
            val state = m.getValue("state").jsonPrimitive.content
            assertTrue("Android 2.0 doesn't know clipboard state $state", MacClipState.entries.any { it.wire == state })
        }
    }

    private class Link(override val peerID: String) : MediaLink {
        var closed = false
        override fun send(payload: ByteArray): Boolean = !closed
        override fun close() {
            closed = true
        }
    }

    private companion object {
        const val ANDROID_ID = "11111111-2222-3333-4444-555555555555"
        const val MAC = "mac-under-test"
        /** Sender messages Android 2.0.0 neither parses nor reads as a stream setting, so ignores. */
        val IGNORED_BY_20 = setOf("macDisplaySleep", "macLockState")

        /** Not for the session: 2.0's app (WorkspaceController) hands these to Remote Finder and the clipboard. */
        val APP_ROUTED = setOf(RemoteFilesWire.REPLY, ClipboardWire.TYPE)
    }
}
