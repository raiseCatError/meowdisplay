package com.raisecaterror.meowdisplay.core

import com.raisecaterror.meowdisplay.core.clipboard.ClipBlobFetch
import com.raisecaterror.meowdisplay.core.clipboard.ClipBlobWire
import com.raisecaterror.meowdisplay.core.clipboard.ClipEvent
import com.raisecaterror.meowdisplay.core.clipboard.ClipHash
import com.raisecaterror.meowdisplay.core.clipboard.ClipKind
import com.raisecaterror.meowdisplay.core.clipboard.ClipboardSync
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
import com.raisecaterror.meowdisplay.core.workspace.RemoteFileKind
import com.raisecaterror.meowdisplay.core.workspace.RemoteFileRoot
import com.raisecaterror.meowdisplay.core.workspace.RemoteFilesReply
import com.raisecaterror.meowdisplay.core.workspace.RemoteFilesWire
import com.raisecaterror.meowdisplay.core.workspace.RemoteTransferQueue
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
import java.security.MessageDigest
import java.util.Base64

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
        // Granted read-only over the recording's own folder; later revoked and asked again (then declined, above).
        assertEquals(listOf("state" to "revoked"), files("files revoked").map { it.op to it.state })
        assertEquals(listOf("state" to "asking"), files("files asking again").map { it.op to it.state })
        val granted = files("files granted").single { it.state == "ready" }
        assertEquals(listOf(RemoteFileRoot("shared", "Shared With Android")), granted.roots)
        val grant = requireNotNull(granted.grant) { "Android 2.0 reads no grant" }
        assertFalse(grant.always)
        assertFalse(grant.allFiles)
        assertTrue(grant.readOnly && grant.canDownload)
        val list = files("files list").single()
        assertEquals("shared", list.root)
        assertEquals(listOf("Photos" to RemoteFileKind.Folder, "notes.txt" to RemoteFileKind.Text), list.entries.map { it.name to it.kind })
        val note = list.entries.single { it.name == "notes.txt" }
        assertEquals(NOTE.size.toLong(), note.size)
        assertEquals(FIXED_DATE, note.modified)
        assertEquals(FIXED_DATE, note.created)
        assertFalse(note.readOnly)
        val download = files("files download").single()
        assertEquals(Triple("download", "notes.txt", NOTE.size.toLong()), Triple(download.op, download.name, download.size))
        assertEquals("text/plain", download.mime)
        val x = requireNotNull(download.x)
        // The range as 2.0's transfer queue takes it: every part for this transfer, then `read` with
        // the range's digest, checked the way 2.0 checks it.
        val read = files("files read")
        val parts = read.filter { it.op == "data" }
        assertTrue(parts.isNotEmpty() && parts.all { it.x == x })
        val bytes = parts.fold(ByteArray(0)) { acc, part -> acc + Base64.getDecoder().decode(requireNotNull(part.dataBase64)) }
        assertEquals(NOTE.toList(), bytes.toList())
        val done = read.last()
        assertEquals(listOf("read", true), listOf(done.op, done.ok))
        assertEquals(0L to NOTE.size, done.offset to done.length)
        assertEquals(RemoteTransferQueue.hex(MessageDigest.getInstance("SHA-256").digest(bytes), 8), done.sha)
        val clip = step("clipboard join").filter { it.type() == ClipboardWire.TYPE }
        assertEquals(listOf("state"), clip.map { it.getValue("op").jsonPrimitive.content })
        assertEquals(listOf("off"), clip.map { it.getValue("state").jsonPrimitive.content })
        // 2.0 reads a state it doesn't know as Off: every state the Mac sends must be one it knows.
        for (m in messages.filter { it.type() == ClipboardWire.TYPE && it["op"]?.jsonPrimitive?.content == "state" }) {
            val state = m.getValue("state").jsonPrimitive.content
            assertTrue("Android 2.0 doesn't know clipboard state $state", MacClipState.entries.any { it.wire == state })
        }
        fun clipIn(name: String) = step(name).filter { it.type() == ClipboardWire.TYPE }
        fun op(m: JsonObject) = m["op"]?.jsonPrimitive?.content
        val ready = clipIn("clipboard ready").single()
        assertEquals(MacClipState.Ready, MacClipState.of(ready.getValue("state").jsonPrimitive.content))
        assertEquals(listOf(true, true), listOf("toDevice", "toMac").map { ready.getValue(it).jsonPrimitive.content.toBoolean() })
        // Copies on the Mac, as 2.0's ClipboardModel takes them: parsed, then applied in order.
        val sync = ClipboardSync(ANDROID_ID)
        fun event(name: String): ClipEvent =
            requireNotNull(ClipEvent.parse(clipIn(name).single { op(it) == "event" })) { "Android 2.0 drops the event in $name" }
        val small = event("clipboard Mac copy")
        assertEquals(ClipboardSync.Decision.Apply, sync.receive(small.header))
        val smallText = requireNotNull(small.items.single().rep(ClipKind.Text))
        assertEquals(SMALL_COPY.toList(), requireNotNull(smallText.inline).toList())
        assertEquals(ClipHash.of(SMALL_COPY), smallText.hash)
        assertEquals(ClipEvent.contentHash(small.items, small.files), small.header.contentHash)
        val large = event("clipboard large Mac copy")
        assertEquals(ClipboardSync.Decision.Apply, sync.receive(large.header))
        val largeText = requireNotNull(large.items.single().rep(ClipKind.Text))
        assertEquals(null, largeText.inline)
        assertEquals(LARGE_COPY.size to 0, largeText.size to largeText.blob)
        // The range, read the way 2.0 reads it (ClipBlobFetch): the read it asks for, then every part and readEnd.
        val fetch = ClipBlobFetch(1, large.id, 0, largeText.size.toLong(), largeText.hash)
        // The recording's read (AndroidReceiverCompatibilityTests) asks for what 2.0 asks for: all 28,000 bytes at once.
        val asked = requireNotNull(fetch.nextRead())
        assertEquals(0L to LARGE_COPY.size.toLong(), asked.getValue("off").jsonPrimitive.content.toLong() to asked.getValue("n").jsonPrimitive.content.toLong())
        val range = clipIn("clipboard read by Android")
        var copied = ByteArray(0)
        for (m in range) when (val s = fetch.handle(m)) {
            is ClipBlobFetch.Step.Failed -> throw AssertionError("Android 2.0 refuses the range: ${s.code}")
            is ClipBlobFetch.Step.RangeDone -> copied = s.bytes
            ClipBlobFetch.Step.More -> {}
        }
        assertTrue(fetch.done)
        assertEquals(LARGE_COPY.toList(), copied.toList())
        // A copy on Android 2.0: the Mac asks for it in a read 2.0 answers (ClipBlobWire.answer).
        val macRead = clipIn("clipboard Android copy").single { op(it) == "read" }
        assertEquals(ANDROID_ID to 1L, macRead.getValue("o").jsonPrimitive.content to macRead.getValue("s").jsonPrimitive.content.toLong())
        assertEquals(0, macRead.getValue("b").jsonPrimitive.content.toInt())
        val off = macRead.getValue("off").jsonPrimitive.content.toLong()
        val n = macRead.getValue("n").jsonPrimitive.content.toInt()
        assertTrue(off == 0L && n in 1..ClipboardWire.READ_MAX && n == LARGE_COPY.size)
        val answer = ClipBlobWire.answer(macRead.getValue("req").jsonPrimitive.content.toInt(), off, LARGE_COPY.reversedArray())
        assertEquals("readEnd", op(answer.last()))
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
        /** The recording's shared file (AndroidReceiverCompatibilityTests.noteText) and its fixed dates. */
        val NOTE = "Hello from the Mac\n".toByteArray()
        /** The recording's clipboard copies (AndroidReceiverCompatibilityTests.smallCopy and largeCopy). */
        val SMALL_COPY = "Copied on the Mac".toByteArray()
        val LARGE_COPY = "MeowDisplay clipboard range ".repeat(1_000).toByteArray()
        const val FIXED_DATE = 1_700_000_000L
        /** Sender messages Android 2.0.0 neither parses nor reads as a stream setting, so ignores. */
        val IGNORED_BY_20 = setOf("macDisplaySleep", "macLockState")

        /** Not for the session: 2.0's app (WorkspaceController) hands these to Remote Finder and the clipboard. */
        val APP_ROUTED = setOf(RemoteFilesWire.REPLY, ClipboardWire.TYPE)
    }
}
