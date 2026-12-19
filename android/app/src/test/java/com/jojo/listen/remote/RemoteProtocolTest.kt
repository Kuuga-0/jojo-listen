package com.jojo.listen.remote

import com.jojo.listen.remote.RemoteProtocol.RemoteCommand
import com.jojo.listen.remote.RemoteProtocol.RemoteFeedback
import com.jojo.listen.remote.RemoteProtocol.RemoteFeedbackKind
import com.jojo.listen.remote.RemoteProtocol.RemoteState
import com.jojo.listen.remote.RemoteProtocol.SeqDeduplicator
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The frozen BLE wire spec, as golden-byte tests: every packet must match
 * the protocol byte-for-byte (the DinMeter firmware and the iOS
 * CoreBluetooth port share it), UTF-8 titles must truncate on character
 * boundaries under any MTU, and malformed packets must die quietly.
 */
class RemoteProtocolTest {

    // -- CMD: golden bytes --------------------------------------------------

    @Test
    fun `a TogglePlayPause command encodes to its exact four bytes`() {
        assertArrayEquals(
            byteArrayOf(0x01, 0x07, 0x01, 0x00),
            RemoteProtocol.encodeCommand(7, RemoteCommand.TogglePlayPause),
        )
    }

    @Test
    fun `multi-step and signed-delta commands encode opcode and i8 arg`() {
        assertArrayEquals(
            byteArrayOf(0x01, 0xFF.toByte(), 0x02, 0x03),
            RemoteProtocol.encodeCommand(255, RemoteCommand.NextCue(3)),
        )
        assertArrayEquals(
            byteArrayOf(0x01, 0x00, 0x03, 0x02),
            RemoteProtocol.encodeCommand(0, RemoteCommand.PrevCue(2)),
        )
        // CycleSpeed(-1): the i8 payload is 0xFF (two's complement).
        assertArrayEquals(
            byteArrayOf(0x01, 0x80.toByte(), 0x06, 0xFF.toByte()),
            RemoteProtocol.encodeCommand(128, RemoteCommand.CycleSpeed(-1)),
        )
        assertArrayEquals(
            byteArrayOf(0x01, 0x05, 0x09, 0x01),
            RemoteProtocol.encodeCommand(5, RemoteCommand.AdjustPass(+1)),
        )
    }

    @Test
    fun `every command round-trips through decode`() {
        val commands = listOf<RemoteCommand>(
            RemoteCommand.TogglePlayPause,
            RemoteCommand.NextCue(3),
            RemoteCommand.PrevCue(2),
            RemoteCommand.ToggleDrill,
            RemoteCommand.ToggleNeedsWork,
            RemoteCommand.CycleSpeed(+1),
            RemoteCommand.CycleSpeed(-1),
            RemoteCommand.CycleSubtitleMode,
            RemoteCommand.AdvanceAbLoop,
            RemoteCommand.AdjustPass(+1),
            RemoteCommand.AdjustPass(-1),
            RemoteCommand.RequestStateSync,
        )
        commands.forEachIndexed { index, command ->
            val packet = RemoteProtocol.decodeCommandPacket(
                RemoteProtocol.encodeCommand(index + 40, command),
            )
            assertEquals(index + 40, packet?.sequence)
            assertEquals(command, packet?.command)
        }
    }

    @Test
    fun `decode rejects wrong versions, unknown opcodes, and bad lengths`() {
        // Version 0x02.
        assertNull(RemoteProtocol.decodeCommandPacket(byteArrayOf(0x02, 0x00, 0x01, 0x00)))
        // Opcode 0x0B is not in the frozen set.
        assertNull(RemoteProtocol.decodeCommandPacket(byteArrayOf(0x01, 0x00, 0x0B, 0x00)))
        // Truncated and over-long packets.
        assertNull(RemoteProtocol.decodeCommandPacket(byteArrayOf(0x01, 0x00, 0x01)))
        assertNull(RemoteProtocol.decodeCommandPacket(byteArrayOf(0x01, 0x00, 0x01, 0x00, 0x00)))
        // Empty.
        assertNull(RemoteProtocol.decodeCommandPacket(ByteArray(0)))
    }

    // -- FEEDBACK: golden bytes ----------------------------------------------

    @Test
    fun `feedback packets encode kind plus little-endian cue index`() {
        assertArrayEquals(
            byteArrayOf(0x01, 0x01, 0x02, 0x00),
            RemoteProtocol.encodeFeedback(RemoteFeedback(RemoteFeedbackKind.LINE_CROSS, 2)),
        )
        assertArrayEquals(
            byteArrayOf(0x01, 0x02, 0x34, 0x12),
            RemoteProtocol.encodeFeedback(RemoteFeedback(RemoteFeedbackKind.NEEDS_WORK_CUE, 0x1234)),
        )
        assertArrayEquals(
            byteArrayOf(0x01, 0x03, 0x01, 0x00),
            RemoteProtocol.encodeFeedback(RemoteFeedback(RemoteFeedbackKind.DRILL_WRAP, 1)),
        )
        assertArrayEquals(
            byteArrayOf(0x01, 0x05, 0x05, 0x00),
            RemoteProtocol.encodeFeedback(RemoteFeedback(RemoteFeedbackKind.COMMAND_ACK, 5)),
        )
    }

    @Test
    fun `clip-level feedback encodes the 0FFFF no-cue marker`() {
        assertArrayEquals(
            byteArrayOf(0x01, 0x04, 0xFF.toByte(), 0xFF.toByte()),
            RemoteProtocol.encodeFeedback(RemoteFeedback(RemoteFeedbackKind.PASS_INCREMENTED)),
        )
    }

    @Test
    fun `feedback round-trips and rejects malformed packets`() {
        val packet = RemoteFeedback(RemoteFeedbackKind.NEEDS_WORK_CUE, 0x1234)
        assertEquals(packet, RemoteProtocol.decodeFeedback(RemoteProtocol.encodeFeedback(packet)))

        val noCue = RemoteFeedback(RemoteFeedbackKind.PASS_INCREMENTED)
        assertEquals(noCue, RemoteProtocol.decodeFeedback(RemoteProtocol.encodeFeedback(noCue)))

        assertNull(RemoteProtocol.decodeFeedback(byteArrayOf(0x02, 0x01, 0x00, 0x00)))
        assertNull(RemoteProtocol.decodeFeedback(byteArrayOf(0x01, 0x06, 0x00, 0x00)))
        assertNull(RemoteProtocol.decodeFeedback(byteArrayOf(0x01, 0x01, 0x00)))
        assertNull(RemoteProtocol.decodeFeedback(byteArrayOf(0x01, 0x01, 0x00, 0x00, 0x00)))
    }

    // -- STATE: golden bytes --------------------------------------------------

    @Test
    fun `a full 100LS snapshot encodes to its exact 16-byte header plus title`() {
        val state = RemoteState(
            isPlaying = true,
            drillMode = true,
            currentCueNeedsWork = true,
            audioOnly = false,
            abLoopActive = true,
            step = 4,
            subtitleMode = 2, // Target
            passCount = 34,
            passTarget = 100,
            cueIndex = 2,
            cueTotal = 8,
            drillCount = 3,
            playbackRate = 1.25f,
            title = "Subway",
        )
        val expected = byteArrayOf(
            0x01,          // version
            0x17,          // flags: playing | drill | cue-needs-work | ab-loop
            0x04,          // step 4
            0x02,          // subtitle mode: Target
            0x22, 0x00,    // pass_count = 34 (LE)
            0x64, 0x00,    // pass_target = 100 (LE)
            0x02, 0x00,    // cue_index = 2 (LE)
            0x08, 0x00,    // cue_total = 8 (LE)
            0x03, 0x00,    // drill_count = 3 (LE)
            0x7D,          // rate_x100 = 125
            0x06,          // title_len = 6
            'S'.code.toByte(), 'u'.code.toByte(), 'b'.code.toByte(),
            'w'.code.toByte(), 'a'.code.toByte(), 'y'.code.toByte(),
        )
        assertArrayEquals(expected, RemoteProtocol.encodeState(state, maxPayloadBytes = 182))
    }

    @Test
    fun `the idle snapshot is all-zero flags with an empty title`() {
        val bytes = RemoteProtocol.encodeState(RemoteState(), maxPayloadBytes = 182)
        assertEquals(16, bytes.size)
        assertEquals(0x01.toByte(), bytes[0])
        assertEquals(0x00.toByte(), bytes[1])
        assertEquals(0x00.toByte(), bytes[2]) // step: none
        assertEquals(0x00.toByte(), bytes[3]) // subtitles off
        assertEquals(0xFF, bytes[8].toInt() and 0xFF) // cue_index = none…
        assertEquals(0xFF, bytes[9].toInt() and 0xFF) // …0xFFFF little-endian
        assertEquals(0, bytes[15].toInt() and 0xFF) // title_len
    }

    @Test
    fun `a state packet round-trips through decode`() {
        val state = RemoteState(
            isPlaying = true,
            drillMode = false,
            currentCueNeedsWork = true,
            audioOnly = true,
            abLoopActive = false,
            step = 5,
            subtitleMode = 3,
            passCount = 34,
            passTarget = 100,
            cueIndex = 9,
            cueTotal = 10,
            drillCount = 1,
            playbackRate = 1.25f,
            title = "地铁通勤",
        )
        val decoded = RemoteProtocol.decodeState(RemoteProtocol.encodeState(state, 182))
        assertEquals(state, decoded)
    }

    @Test
    fun `rate_x100 clamps to the 50 to 200 spec range`() {
        fun rateBytes(rate: Float): Int =
            RemoteProtocol.encodeState(RemoteState(playbackRate = rate), 20)[14].toInt() and 0xFF

        assertEquals(50, rateBytes(0.25f))
        assertEquals(50, rateBytes(0.5f))
        assertEquals(125, rateBytes(1.25f))
        assertEquals(200, rateBytes(2.0f))
        assertEquals(200, rateBytes(3.0f))
    }

    @Test
    fun `u16 fields clamp instead of wrapping`() {
        val bytes = RemoteProtocol.encodeState(
            RemoteState(passCount = 70_000, passTarget = 100, cueTotal = 70_000, drillCount = 3),
            20,
        )
        assertEquals(0xFFFF, (bytes[4].toInt() and 0xFF) or ((bytes[5].toInt() and 0xFF) shl 8))
        assertEquals(100, (bytes[6].toInt() and 0xFF) or ((bytes[7].toInt() and 0xFF) shl 8))
        assertEquals(0xFFFF, (bytes[10].toInt() and 0xFF) or ((bytes[11].toInt() and 0xFF) shl 8))
    }

    // -- STATE title truncation (MTU + UTF-8 safety) ----------------------------

    @Test
    fun `a 20-byte MTU cap truncates the title on a character boundary`() {
        // 20 − 16 header = 4 title bytes; "Café…"'s é is 2 bytes, so the cut
        // lands before it — never inside a multi-byte character.
        val bytes = RemoteProtocol.encodeState(
            RemoteState(title = "Café Encounter — Ep. 3"),
            maxPayloadBytes = 20,
        )
        assertEquals(19, bytes.size) // 16 + 3 ("Caf")
        assertEquals(3, bytes[15].toInt() and 0xFF)
        val decoded = RemoteProtocol.decodeState(bytes)!!
        assertEquals("Caf", decoded.title)
    }

    @Test
    fun `a CJK title truncates whole characters under a small MTU`() {
        // 地铁通勤 = 4 × 3 bytes; a 4-byte cap keeps exactly one character.
        val bytes = RemoteProtocol.encodeState(RemoteState(title = "地铁通勤"), maxPayloadBytes = 20)
        assertEquals(19, bytes.size)
        assertEquals(3, bytes[15].toInt() and 0xFF)
        assertEquals("地", RemoteProtocol.decodeState(bytes)!!.title)
    }

    @Test
    fun `a CJK title rides whole under the negotiated 182-byte MTU`() {
        val bytes = RemoteProtocol.encodeState(RemoteState(title = "地铁通勤"), maxPayloadBytes = 182)
        assertEquals(28, bytes.size) // 16 + 12
        assertEquals(12, bytes[15].toInt() and 0xFF)
        assertEquals("地铁通勤", RemoteProtocol.decodeState(bytes)!!.title)
    }

    @Test
    fun `the 48-byte title ceiling holds even with a huge MTU`() {
        // 20 CJK characters = 60 bytes; the spec's 48-byte ceiling keeps 16.
        val title = "一二三四五六七八九十壹贰叁肆伍陆柒捌玖拾"
        val bytes = RemoteProtocol.encodeState(RemoteState(title = title), maxPayloadBytes = 182)
        assertEquals(48, bytes[15].toInt() and 0xFF)
        assertEquals(64, bytes.size)
        assertEquals(title.take(16), RemoteProtocol.decodeState(bytes)!!.title)
    }

    @Test
    fun `truncation never splits a surrogate pair`() {
        // Each 🎧 is a 4-byte surrogate pair on the wire; a 4-byte cap keeps
        // exactly one, and decode never sees half a pair.
        val bytes = RemoteProtocol.encodeState(RemoteState(title = "🎧🎧🎧"), maxPayloadBytes = 20)
        assertEquals(4, bytes[15].toInt() and 0xFF)
        assertEquals("🎧", RemoteProtocol.decodeState(bytes)!!.title)
    }

    // -- STATE decode rejection --------------------------------------------------

    @Test
    fun `decode rejects short, wrong-version, and inconsistent-length packets`() {
        assertNull(RemoteProtocol.decodeState(ByteArray(15)))
        assertNull(RemoteProtocol.decodeState(ByteArray(16))) // version byte is 0x00

        val valid = RemoteProtocol.encodeState(RemoteState(title = "Subway"), 182)
        // Wrong version.
        assertNull(RemoteProtocol.decodeState(byteArrayOf(valid[0].inc()) + valid.copyOfRange(1, valid.size)))

        // title_len lies (says 10, delivers 6).
        val lying = valid.copyOf()
        lying[15] = 10
        assertNull(RemoteProtocol.decodeState(lying))

        // title_len beyond the spec's 48.
        val oversized = ByteArray(16)
        oversized[0] = 0x01
        oversized[15] = 49
        assertNull(RemoteProtocol.decodeState(oversized))
    }

    // -- SeqDeduplicator -----------------------------------------------------------

    @Test
    fun `a repeated sequence number is dropped once seen`() {
        val dedup = SeqDeduplicator()
        assertTrue(dedup.accept(42))
        assertFalse(dedup.accept(42)) // BLE retransmission
        assertTrue(dedup.accept(43))
        assertFalse(dedup.accept(43))
    }

    @Test
    fun `u8 wrap-around is just more fresh values`() {
        val dedup = SeqDeduplicator()
        assertTrue(dedup.accept(254))
        assertTrue(dedup.accept(255))
        assertTrue(dedup.accept(0))
        assertTrue(dedup.accept(1))
        assertFalse(dedup.accept(1)) // …but re-notify of the newest is still a duplicate
    }

    @Test
    fun `a sequence number older than the window becomes fresh again`() {
        val dedup = SeqDeduplicator()
        (0..15).forEach { i -> assertTrue(dedup.accept(i)) } // window fills
        assertTrue(dedup.accept(16)) // evicts seq 0
        assertTrue(dedup.accept(0)) // genuinely new packet with a recycled seq
    }

    @Test
    fun `reset forgets everything`() {
        val dedup = SeqDeduplicator()
        assertTrue(dedup.accept(42))
        dedup.reset()
        assertTrue(dedup.accept(42))
    }
}
