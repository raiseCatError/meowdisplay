package com.raisecaterror.meowdisplay.core

import com.raisecaterror.meowdisplay.core.remote.RemoteEndpointsWire
import com.raisecaterror.meowdisplay.core.session.HelloFields
import com.raisecaterror.meowdisplay.core.session.InMemorySessionPolicyStore
import com.raisecaterror.meowdisplay.core.session.InputWireState
import com.raisecaterror.meowdisplay.core.session.MediaLink
import com.raisecaterror.meowdisplay.core.session.ReceiverMessages
import com.raisecaterror.meowdisplay.core.session.ReceiverSession
import com.raisecaterror.meowdisplay.core.session.SenderMessage
import com.raisecaterror.meowdisplay.core.session.SessionEvent
import com.raisecaterror.meowdisplay.core.session.WireProtocol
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
        for (message in messages) {
            val text = message.toString()
            val parsed = SenderMessage.parse(text)
            assertNotNull("Android 2.0 drops ${message.type()}: $text", parsed)
            if (parsed is SenderMessage.RemoteEndpoints) {
                val report = RemoteEndpointsWire.decode(parsed.frame)
                assertNotNull("remoteEndpoints frame: $text", report)
            }
        }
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
        val inputStates = mutableListOf<Pair<InputWireState, Boolean>>()
        val videoStates = mutableListOf<Boolean>()
        for (message in messages) {
            val before = events.size
            session.onFrame(link, message.toString().toByteArray())
            for (event in events.drop(before)) {
                when (event) {
                    is SessionEvent.InputState -> inputStates += event.state to event.allowed
                    is SessionEvent.VideoState -> videoStates += event.enabled
                    is SessionEvent.Disconnected -> throw AssertionError("${message.type()} ended the session: ${event.reason}")
                    else -> Unit
                }
            }
        }
        assertFalse("the link stays open", link.closed)
        val welcome = step("hello").first { it.type() == "welcome" }
        assertEquals(welcome.getValue("pv").jsonPrimitive.content.toInt(), session.senderProtocolVersion)
        assertTrue("the Mac's invitation is taken", session.isAdmitted)
        assertEquals(
            listOf(InputWireState.Off to false, InputWireState.Requesting to false,
                   InputWireState.Allowed to true, InputWireState.Off to false),
            inputStates.distinctConsecutive(),
        )
        assertFalse(session.inputAllowed)
        assertEquals(listOf(true, false, true), videoStates.distinctConsecutive())
    }

    private fun <T> List<T>.distinctConsecutive(): List<T> = filterIndexed { i, v -> i == 0 || this[i - 1] != v }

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
    }
}
