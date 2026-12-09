package com.jojo.listen.remote

import java.util.UUID
import kotlin.math.roundToInt

/**
 * The frozen BLE GATT protocol v1 between the Android Companion and the
 * M5Stack DinMeter hardware Remote ("JoJo Remote") — CONTEXT.md's "Remote"
 * role: hands-free rotary / button commands in the pocket, live 100LS state
 * and pocket feedback out.
 *
 * Every wire detail lives here, byte-for-byte:
 *  - little-endian throughout;
 *  - `CMD`   (Remote → Phone, Notify, 4 bytes): `[0x01, seq, opcode, arg(i8)]`;
 *  - `FEEDBACK` (Phone → Remote, 4 bytes): `[0x01, kind, cue_lo, cue_hi]`
 *    (`0xFFFF` = no cue);
 *  - `STATE` (Phone → Remote, 16-byte header + `0..=48` UTF-8 title bytes).
 *
 * Pure Kotlin — no Android imports — so the whole codec is JVM-testable
 * (see `RemoteProtocolTest`) and the R1 Rust core / R3 iOS CoreBluetooth
 * ports share the exact same frozen spec.
 */
object RemoteProtocol {

    /** Wire protocol version — the first byte of every packet. */
    const val PROTOCOL_VERSION: Int = 0x01

    /** The name the DinMeter advertises (`Complete Local Name`). */
    const val ADVERTISED_NAME = "JoJo Remote"

    // -- GATT identifiers ------------------------------------------------------

    /** Primary JoJo Remote service UUID. */
    val REMOTE_SERVICE_UUID: UUID = UUID.fromString("6a6f6a6f-0001-4c53-9100-6c697374656e")

    /** Remote → Phone commands (Notify). */
    val CMD_CHARACTERISTIC_UUID: UUID = UUID.fromString("6a6f6a6f-0002-4c53-9100-6c697374656e")

    /** Phone → Remote live 100LS state (Write / WriteWithoutResponse). */
    val STATE_CHARACTERISTIC_UUID: UUID = UUID.fromString("6a6f6a6f-0003-4c53-9100-6c697374656e")

    /** Phone → Remote pocket feedback (WriteWithoutResponse / Write). */
    val FEEDBACK_CHARACTERISTIC_UUID: UUID = UUID.fromString("6a6f6a6f-0004-4c53-9100-6c697374656e")

    /** Standard BLE Battery Service. */
    val BATTERY_SERVICE_UUID: UUID = UUID.fromString("0000180f-0000-1000-8000-00805f9b34fb")

    /** Standard Battery Level (u8, 0..100 %). */
    val BATTERY_LEVEL_CHARACTERISTIC_UUID: UUID = UUID.fromString("00002a19-0000-1000-8000-00805f9b34fb")

    /** Standard Client Characteristic Configuration descriptor (CCCD). */
    val CCCD_UUID: UUID = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb")

    // -- Packet geometry ---------------------------------------------------------

    const val CMD_PACKET_SIZE = 4
    const val FEEDBACK_PACKET_SIZE = 4
    const val STATE_HEADER_SIZE = 16
    const val MAX_TITLE_BYTES = 48

    /** The default ATT payload before any MTU exchange (`23 − 3`). */
    const val DEFAULT_MAX_PAYLOAD_BYTES = 20

    /** The MTU the transport requests (`185 − 3` = 182 usable bytes). */
    const val REQUESTED_MTU = 185

    /** `0xFFFF` — "no cue index" on the wire. */
    const val NO_CUE_INDEX = 0xFFFF

    // STATE flags (byte 1).
    const val FLAG_PLAYING = 0x01
    const val FLAG_DRILL_MODE = 0x02
    const val FLAG_CUE_NEEDS_WORK = 0x04
    const val FLAG_AUDIO_ONLY = 0x08
    const val FLAG_AB_LOOP_ACTIVE = 0x10

    // -------------------------------------------------------------------
    // Connection state (transport → UI)
    // -------------------------------------------------------------------

    /** Where the phone-side Central is in its dance with the DinMeter. */
    sealed interface RemoteConnectionState {
        /** Idle: never started, or cleanly stopped / dropped. */
        data object Disconnected : RemoteConnectionState

        /** Looking for the advertised `JoJo Remote` service. */
        data object Scanning : RemoteConnectionState

        /** GATT link opening (connect → MTU → service discovery). */
        data object Connecting : RemoteConnectionState

        /** Live: commands in, STATE/FEEDBACK out. [batteryPercent] until
         *  the first Battery Service read/notify arrives. */
        data class Connected(val name: String, val batteryPercent: Int?) : RemoteConnectionState
    }

    // -------------------------------------------------------------------
    // Commands (Remote → Phone)
    // -------------------------------------------------------------------

    /** Every opcode the rotary / buttons can produce. */
    enum class Opcode(val code: Int) {
        TOGGLE_PLAY_PAUSE(0x01),
        NEXT_CUE(0x02),
        PREV_CUE(0x03),
        TOGGLE_DRILL(0x04),
        TOGGLE_NEEDS_WORK(0x05),
        CYCLE_SPEED(0x06),
        CYCLE_SUBTITLE_MODE(0x07),
        ADVANCE_AB_LOOP(0x08),
        ADJUST_PASS(0x09),
        REQUEST_STATE_SYNC(0x0A),
        ;

        companion object {
            fun fromCode(code: Int): Opcode? = entries.firstOrNull { it.code == code }
        }
    }

    /** One decoded remote command; the payload byte becomes [arg]. */
    sealed interface RemoteCommand {
        data object TogglePlayPause : RemoteCommand

        /** Step forward [steps] subtitle lines (Drill-aware). */
        data class NextCue(val steps: Int) : RemoteCommand

        /** Step back [steps] subtitle lines (Drill-aware). */
        data class PrevCue(val steps: Int) : RemoteCommand

        /** Step-4: auto-lock the loop to the line under the playhead. */
        data object ToggleDrill : RemoteCommand

        /** 待加强: toggle the mark on the line under the playhead. */
        data object ToggleNeedsWork : RemoteCommand

        /** `delta` = +1 / −1 around the current speed stop. */
        data class CycleSpeed(val delta: Int) : RemoteCommand

        /** Off → Native → Target → Dual → Off. */
        data object CycleSubtitleMode : RemoteCommand

        /** One tap of the A–B cycle: A → B → loop → clear. */
        data object AdvanceAbLoop : RemoteCommand

        /** Manual ±1 on the whole-clip Pass counter. */
        data class AdjustPass(val delta: Int) : RemoteCommand

        /** "Send me the full STATE packet now." */
        data object RequestStateSync : RemoteCommand
    }

    /** A CMD packet after decode: the dedup sequence plus its command. */
    data class RemoteCommandPacket(val sequence: Int, val command: RemoteCommand)

    /**
     * Encodes a CMD packet: `[version, seq, opcode, arg(i8)]`.
     *
     * Multi-step commands (NextCue / PrevCue) carry their step count as the
     * signed payload byte; deltas (CycleSpeed / AdjustPass) keep their sign;
     * flags commands send `0`.
     */
    fun encodeCommand(sequence: Int, command: RemoteCommand): ByteArray {
        val (opcode, arg) = when (command) {
            is RemoteCommand.TogglePlayPause -> Opcode.TOGGLE_PLAY_PAUSE to 0
            is RemoteCommand.NextCue -> Opcode.NEXT_CUE to command.steps
            is RemoteCommand.PrevCue -> Opcode.PREV_CUE to command.steps
            is RemoteCommand.ToggleDrill -> Opcode.TOGGLE_DRILL to 0
            is RemoteCommand.ToggleNeedsWork -> Opcode.TOGGLE_NEEDS_WORK to 0
            is RemoteCommand.CycleSpeed -> Opcode.CYCLE_SPEED to command.delta
            is RemoteCommand.CycleSubtitleMode -> Opcode.CYCLE_SUBTITLE_MODE to 0
            is RemoteCommand.AdvanceAbLoop -> Opcode.ADVANCE_AB_LOOP to 0
            is RemoteCommand.AdjustPass -> Opcode.ADJUST_PASS to command.delta
            is RemoteCommand.RequestStateSync -> Opcode.REQUEST_STATE_SYNC to 0
        }
        val seq = sequence and 0xFF
        return byteArrayOf(
            PROTOCOL_VERSION.toByte(),
            seq.toByte(),
            opcode.code.toByte(),
            arg.toByte(),
        )
    }

    /**
     * Decodes a CMD packet. Returns `null` — never throws — when the packet
     * is malformed (wrong length / version / unknown opcode); callers drop
     * bad bytes quietly.
     */
    fun decodeCommandPacket(bytes: ByteArray): RemoteCommandPacket? {
        if (bytes.size != CMD_PACKET_SIZE) return null
        if (bytes[0] != PROTOCOL_VERSION.toByte()) return null
        val opcode = Opcode.fromCode(bytes[2].toInt() and 0xFF) ?: return null
        val arg = bytes[3].toInt() // signed i8
        val command = when (opcode) {
            Opcode.TOGGLE_PLAY_PAUSE -> RemoteCommand.TogglePlayPause
            Opcode.NEXT_CUE -> RemoteCommand.NextCue(arg)
            Opcode.PREV_CUE -> RemoteCommand.PrevCue(arg)
            Opcode.TOGGLE_DRILL -> RemoteCommand.ToggleDrill
            Opcode.TOGGLE_NEEDS_WORK -> RemoteCommand.ToggleNeedsWork
            Opcode.CYCLE_SPEED -> RemoteCommand.CycleSpeed(arg)
            Opcode.CYCLE_SUBTITLE_MODE -> RemoteCommand.CycleSubtitleMode
            Opcode.ADVANCE_AB_LOOP -> RemoteCommand.AdvanceAbLoop
            Opcode.ADJUST_PASS -> RemoteCommand.AdjustPass(arg)
            Opcode.REQUEST_STATE_SYNC -> RemoteCommand.RequestStateSync
        }
        return RemoteCommandPacket(sequence = bytes[1].toInt() and 0xFF, command = command)
    }

    // -------------------------------------------------------------------
    // Pocket feedback (Phone → Remote)
    // -------------------------------------------------------------------

    /** What the learner *feels* from the pocket (CONTEXT.md "Remote"). */
    enum class RemoteFeedbackKind(val code: Int) {
        /** A subtitle line went by. */
        LINE_CROSS(0x01),

        /** The line entering is on the Needs-work list. */
        NEEDS_WORK_CUE(0x02),

        /** One completed Drill repetition of the locked line. */
        DRILL_WRAP(0x03),

        /** The whole-clip Pass counter moved (ADR-0001). */
        PASS_INCREMENTED(0x04),

        /** A remote command landed and was applied. */
        COMMAND_ACK(0x05),
        ;

        companion object {
            fun fromCode(code: Int): RemoteFeedbackKind? =
                entries.firstOrNull { it.code == code }
        }
    }

    /**
     * One FEEDBACK packet. [cueIndex] is the line the event is about, or
     * `null` for clip-level events (wire `0xFFFF`).
     */
    data class RemoteFeedback(val kind: RemoteFeedbackKind, val cueIndex: Int? = null)

    /** Encodes a FEEDBACK packet: `[version, kind, cue_lo, cue_hi]`. */
    fun encodeFeedback(feedback: RemoteFeedback): ByteArray {
        val cue = feedback.cueIndex ?: NO_CUE_INDEX
        val cueU16 = cue.coerceIn(0, 0xFFFF)
        return byteArrayOf(
            PROTOCOL_VERSION.toByte(),
            feedback.kind.code.toByte(),
            (cueU16 and 0xFF).toByte(),
            ((cueU16 shr 8) and 0xFF).toByte(),
        )
    }

    /** Decodes a FEEDBACK packet; `null` when malformed. */
    fun decodeFeedback(bytes: ByteArray): RemoteFeedback? {
        if (bytes.size != FEEDBACK_PACKET_SIZE) return null
        if (bytes[0] != PROTOCOL_VERSION.toByte()) return null
        val kind = RemoteFeedbackKind.fromCode(bytes[1].toInt() and 0xFF) ?: return null
        val cue = (bytes[2].toInt() and 0xFF) or ((bytes[3].toInt() and 0xFF) shl 8)
        return RemoteFeedback(kind = kind, cueIndex = if (cue == NO_CUE_INDEX) null else cue)
    }

    // -------------------------------------------------------------------
    // Live 100LS state (Phone → Remote)
    // -------------------------------------------------------------------

    /**
     * The phone-side study snapshot. The codec maps it onto the 16-byte
     * header; [RemoteState.title] rides after it as UTF-8 (≤48 bytes).
     */
    data class RemoteState(
        val isPlaying: Boolean = false,
        val drillMode: Boolean = false,
        val currentCueNeedsWork: Boolean = false,
        val audioOnly: Boolean = false,
        val abLoopActive: Boolean = false,
        /** Advisory 100LS Step, 1..5 — `null` when none. */
        val step: Int? = null,
        /** 0=Off, 1=Native, 2=Target, 3=Dual. */
        val subtitleMode: Int = 0,
        val passCount: Int = 0,
        val passTarget: Int = 100,
        /** 0-based cue under the playhead — `null` when none. */
        val cueIndex: Int? = null,
        val cueTotal: Int = 0,
        /** Drill tally of the active line (Step-4 "until fluent"). */
        val drillCount: Int = 0,
        val playbackRate: Float = 1f,
        val title: String = "",
    )

    /**
     * Encodes the STATE packet (16-byte header + title).
     *
     * [maxPayloadBytes] is the negotiated ATT payload (MTU − 3, default 20):
     * the title truncates to `min(48, maxPayloadBytes − 16)` bytes — always
     * on a UTF-8 character boundary, so CJK titles never turn into mojibake
     * on the DinMeter display.
     */
    fun encodeState(state: RemoteState, maxPayloadBytes: Int = DEFAULT_MAX_PAYLOAD_BYTES): ByteArray {
        var flags = 0
        if (state.isPlaying) flags = flags or FLAG_PLAYING
        if (state.drillMode) flags = flags or FLAG_DRILL_MODE
        if (state.currentCueNeedsWork) flags = flags or FLAG_CUE_NEEDS_WORK
        if (state.audioOnly) flags = flags or FLAG_AUDIO_ONLY
        if (state.abLoopActive) flags = flags or FLAG_AB_LOOP_ACTIVE

        val titleCap = (maxPayloadBytes - STATE_HEADER_SIZE).coerceIn(0, MAX_TITLE_BYTES)
        // truncateUtf8 caps on a character boundary, so the length byte
        // (0..=48) always describes whole UTF-8 characters.
        val titleBytes = truncateUtf8(state.title, titleCap).toByteArray(Charsets.UTF_8)

        val packet = ByteArray(STATE_HEADER_SIZE + titleBytes.size)
        packet[0] = PROTOCOL_VERSION.toByte()
        packet[1] = flags.toByte()
        packet[2] = (state.step ?: 0).coerceIn(0, 5).toByte()
        packet[3] = state.subtitleMode.coerceIn(0, 3).toByte()
        writeU16(packet, 4, state.passCount)
        writeU16(packet, 6, state.passTarget)
        writeU16(packet, 8, state.cueIndex ?: NO_CUE_INDEX)
        writeU16(packet, 10, state.cueTotal)
        writeU16(packet, 12, state.drillCount)
        // rate_x100: u8, clamped to the spec's 50..200 (0.5× … 2.0×).
        val rateX100 = (state.playbackRate * 100f).roundToInt().coerceIn(50, 200)
        packet[14] = rateX100.toByte()
        packet[15] = titleBytes.size.toByte()
        titleBytes.copyInto(packet, STATE_HEADER_SIZE)
        return packet
    }

    /** Decodes a STATE packet; `null` when malformed (bad version / length). */
    fun decodeState(bytes: ByteArray): RemoteState? {
        if (bytes.size < STATE_HEADER_SIZE) return null
        if (bytes[0] != PROTOCOL_VERSION.toByte()) return null
        val titleLen = bytes[15].toInt() and 0xFF
        if (titleLen > MAX_TITLE_BYTES) return null
        if (bytes.size != STATE_HEADER_SIZE + titleLen) return null
        val flags = bytes[1].toInt() and 0xFF
        return RemoteState(
            isPlaying = flags and 0x01 != 0,
            drillMode = flags and 0x02 != 0,
            currentCueNeedsWork = flags and 0x04 != 0,
            audioOnly = flags and 0x08 != 0,
            abLoopActive = flags and 0x10 != 0,
            step = (bytes[2].toInt() and 0xFF).takeIf { it in 1..5 },
            subtitleMode = (bytes[3].toInt() and 0xFF).coerceIn(0, 3),
            passCount = readU16(bytes, 4),
            passTarget = readU16(bytes, 6),
            cueIndex = readU16(bytes, 8).takeIf { it != NO_CUE_INDEX },
            cueTotal = readU16(bytes, 10),
            drillCount = readU16(bytes, 12),
            playbackRate = (bytes[14].toInt() and 0xFF) / 100f,
            title = String(bytes, STATE_HEADER_SIZE, titleLen, Charsets.UTF_8),
        )
    }

    // -------------------------------------------------------------------
    // Sequence deduplication
    // -------------------------------------------------------------------

    /**
     * Drops BLE retransmission duplicates: the DinMeter stamps every command
     * with a rolling `u8` sequence; a re-notified packet repeats its seq.
     *
     * A bounded window (not just "different from the last") so reordering
     * can't resurrect a duplicate, and wrap-around (255 → 0 → 1 …) is just
     * another fresh value.
     */
    class SeqDeduplicator(private val windowSize: Int = DEFAULT_WINDOW) {

        private val window = ArrayDeque<Int>()
        private val seen = HashSet<Int>()

        /** @return true when [sequence] is fresh, false when it's a duplicate. */
        @Synchronized
        fun accept(sequence: Int): Boolean {
            val seq = sequence and 0xFF
            if (seq in seen) return false
            seen.add(seq)
            window.addLast(seq)
            while (window.size > windowSize) {
                seen.remove(window.removeFirst())
            }
            return true
        }

        @Synchronized
        fun reset() {
            window.clear()
            seen.clear()
        }

        companion object {
            /** Generous vs. realistic notify reordering on a single link. */
            const val DEFAULT_WINDOW = 16
        }
    }

    // -------------------------------------------------------------------
    // Internals
    // -------------------------------------------------------------------

    private fun writeU16(target: ByteArray, offset: Int, value: Int) {
        val v = value.coerceIn(0, 0xFFFF)
        target[offset] = (v and 0xFF).toByte()
        target[offset + 1] = ((v shr 8) and 0xFF).toByte()
    }

    private fun readU16(source: ByteArray, offset: Int): Int =
        (source[offset].toInt() and 0xFF) or ((source[offset + 1].toInt() and 0xFF) shl 8)

    /**
     * The longest prefix of [text] whose UTF-8 encoding fits [maxBytes],
     * cut on a code-point boundary — a 3-byte CJK char is never split into
     * replacement characters.
     */
    internal fun truncateUtf8(text: String, maxBytes: Int): String {
        if (maxBytes <= 0) return ""
        if (text.isEmpty()) return text
        if (text.toByteArray(Charsets.UTF_8).size <= maxBytes) return text
        val out = StringBuilder()
        var used = 0
        var index = 0
        while (index < text.length) {
            val codePoint = text.codePointAt(index)
            val charCount = Character.charCount(codePoint)
            val byteCount = when {
                codePoint <= 0x7F -> 1
                codePoint <= 0x7FF -> 2
                codePoint <= 0xFFFF -> 3
                else -> 4
            }
            if (used + byteCount > maxBytes) break
            out.appendCodePoint(codePoint)
            used += byteCount
            index += charCount
        }
        return out.toString()
    }
}
