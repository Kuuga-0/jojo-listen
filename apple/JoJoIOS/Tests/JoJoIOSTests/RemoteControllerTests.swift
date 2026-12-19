import Foundation
@testable import JoJoIOSCore
import JoJoKit
import Testing

/// The BLE JoJo Remote: byte-for-byte protocol encode/decode against the
/// frozen GATT contract v1, `SeqDeduplicator` wrap-around & duplicate
/// suppression, every `RemoteCommand` opcode routed through the real
/// `RemoteController` into the player session over a fake transport,
/// and the outbound STATE / FEEDBACK pushes on mutations & events.
@Suite
@MainActor
struct RemoteControllerTests {

    // MARK: - Harness

    /// A live remote controller over a started session + recording
    /// transport, already "connected" so pushes flow.
    private func makeRemote(
        needsWorkCue: Int? = nil,
        passCount: Int = 0,
        step: StudyStep = .shadowing
    ) async throws ->
        (
            remote: RemoteController,
            transport: RecordingBleRemoteTransport,
            session: CompanionPlayerSession,
            core: InMemoryJoJoCoreClient
        ) {
        let core = try await Fixtures.makeClientWithClip(
            needsWorkCue: needsWorkCue,
            passCount: passCount,
            step: step
        )
        let transport = RecordingBleRemoteTransport()
        let container = Fixtures.makeTestContainer(core: core, remoteTransport: transport)
        let session = CompanionPlayerSession(container: container)
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        let remote = RemoteController(container: container, transport: transport)
        remote.attach(session: session)
        transport.reportState(.connected(name: "JoJo Remote", batteryPercent: 87))
        // The attach/connect force-pushes STATE on the next runloop hop.
        await Fixtures.waitUntil { !transport.writtenStateData.isEmpty }
        return (remote, transport, session, core)
    }

    private func deliver(
        _ transport: RecordingBleRemoteTransport,
        seq: UInt8,
        _ command: RemoteCommand
    ) {
        transport.deliver(RemoteCommandPacket(seq: seq, command: command))
    }

    private func lastState(_ transport: RecordingBleRemoteTransport) -> RemoteState? {
        transport.writtenStateData.last.flatMap { RemoteState.decode($0) }
    }

    private func lastFeedback(_ transport: RecordingBleRemoteTransport) -> RemoteFeedback? {
        transport.writtenFeedbackData.last.flatMap { RemoteFeedback.decode($0) }
    }

    // MARK: - CMD packet bytes

    @Test
    func commandPacketEncodesTheExactFourFrozenBytes() {
        let packet = RemoteCommandPacket(seq: 0x07, command: .nextCue(steps: 3))
        #expect(packet.encoded == [0x01, 0x07, 0x02, 0x03])
        #expect(
            RemoteCommandPacket(seq: 255, command: .togglePlayPause).encoded
                == [0x01, 0xFF, 0x01, 0x00]
        )
        // Negative args ride as their two's-complement byte.
        #expect(
            RemoteCommandPacket(seq: 2, command: .cycleSpeed(delta: -1)).encoded
                == [0x01, 0x02, 0x06, 0xFF]
        )
        #expect(
            RemoteCommandPacket(seq: 9, command: .adjustPass(delta: -1)).encoded
                == [0x01, 0x09, 0x09, 0xFF]
        )
    }

    @Test
    func commandPacketDecodesEveryOpcodeByteForByte() throws {
        // Every frozen opcode, each way.
        let cases: [(UInt8, Int8, RemoteCommand)] = [
            (0x01, 0, .togglePlayPause),
            (0x02, 3, .nextCue(steps: 3)),
            (0x03, 2, .prevCue(steps: 2)),
            (0x04, 0, .toggleDrill),
            (0x05, 0, .toggleNeedsWork),
            (0x06, -1, .cycleSpeed(delta: -1)),
            (0x07, 0, .cycleSubtitleMode),
            (0x08, 0, .advanceAbLoop),
            (0x09, 1, .adjustPass(delta: 1)),
            (0x0A, 0, .requestStateSync),
        ]
        for (opcode, arg, command) in cases {
            let packet = try #require(
                RemoteCommandPacket.decode([0x01, 0x42, opcode, UInt8(bitPattern: arg)])
            )
            #expect(packet.seq == 0x42)
            #expect(packet.command == command)
            #expect(RemoteCommandPacket(seq: 0x42, command: command).encoded[2] == opcode)
        }
    }

    @Test
    func commandPacketDecodeRejectsMalformedBytes() {
        #expect(RemoteCommandPacket.decode([0x01, 0x01, 0x01, 0x00]) != nil)
        #expect(RemoteCommandPacket.decode([0x02, 0x01, 0x01, 0x00]) == nil, "wrong version")
        #expect(RemoteCommandPacket.decode([0x01, 0x01, 0x01]) == nil, "too short")
        #expect(RemoteCommandPacket.decode([0x01, 0x01, 0x01, 0x00, 0x00]) == nil, "too long")
        #expect(RemoteCommandPacket.decode([]) == nil, "empty")
        #expect(RemoteCommandPacket.decode([0x01, 0x01, 0x0B, 0x00]) == nil, "unknown opcode")
    }

    // MARK: - FEEDBACK packet bytes

    @Test
    func feedbackEncodesTheExactFourFrozenBytes() {
        #expect(
            RemoteFeedback(kind: .lineCross, cueIndex: 3).encoded
                == [0x01, 0x01, 0x03, 0x00]
        )
        #expect(
            RemoteFeedback(kind: .needsWorkCue, cueIndex: 0x0102).encoded
                == [0x01, 0x02, 0x02, 0x01]
        )
        #expect(RemoteFeedback(kind: .drillWrap).encoded == [0x01, 0x03, 0xFF, 0xFF])
        #expect(RemoteFeedback(kind: .passIncremented).encoded == [0x01, 0x04, 0xFF, 0xFF])
        #expect(RemoteFeedback(kind: .commandAck, cueIndex: 7).encoded == [0x01, 0x05, 0x07, 0x00])
    }

    @Test
    func feedbackDecodesRoundTripAndRejectsMalformedBytes() throws {
        let feedback = try #require(RemoteFeedback.decode([0x01, 0x02, 0xFF, 0xFF]))
        #expect(feedback.kind == .needsWorkCue)
        #expect(feedback.cueIndex == nil, "0xFFFF is the no-cue sentinel")
        let roundTrip = try #require(
            RemoteFeedback.decode(RemoteFeedback(kind: .lineCross, cueIndex: 511).encoded)
        )
        #expect(roundTrip.kind == .lineCross)
        #expect(roundTrip.cueIndex == 511)
        #expect(RemoteFeedback.decode([0x02, 0x01, 0x00, 0x00]) == nil, "wrong version")
        #expect(RemoteFeedback.decode([0x01, 0x01, 0x00]) == nil, "too short")
        #expect(RemoteFeedback.decode([0x01, 0x06, 0x00, 0x00]) == nil, "unknown kind")
    }

    // MARK: - STATE packet bytes

    @Test
    func stateEncodesTheExactFrozenHeaderPlusTitle() {
        let state = RemoteState(
            isPlaying: true,
            isDrillMode: false,
            currentCueNeedsWork: true,
            isAudioOnly: true,
            isAbLoopActive: false,
            step: 3,
            subtitleMode: 2,
            passCount: 12,
            passTarget: 100,
            cueIndex: 7,
            cueTotal: 240,
            drillCount: 4,
            rateX100: 125,
            title: "Episode"
        )
        #expect(state.flagsByte == (0x01 | 0x04 | 0x08))
        #expect(state.encoded() == [
            0x01,       // version
            0x0D,       // flags: playing | needs-work | audio-only
            3,          // step
            2,          // subtitle mode: Target
            12, 0,      // pass_count (LE)
            100, 0,     // pass_target (LE)
            7, 0,       // cue_index (LE)
            240, 0,     // cue_total (LE)
            4, 0,       // drill_count (LE)
            125,        // rate_x100
            7,          // title_len
            UInt8(ascii: "E"), UInt8(ascii: "p"), UInt8(ascii: "i"),
            UInt8(ascii: "s"), UInt8(ascii: "o"), UInt8(ascii: "d"), UInt8(ascii: "e"),
        ])
    }

    @Test
    func stateEncodesEveryFlagBitAndTheNoCueSentinel() {
        var state = RemoteState(
            isPlaying: false, isDrillMode: true, currentCueNeedsWork: false,
            isAudioOnly: false, isAbLoopActive: true,
            step: 5, subtitleMode: 3, passCount: 0, passTarget: 100,
            cueIndex: nil, cueTotal: 0, drillCount: 0, rateX100: 50, title: ""
        )
        #expect(state.flagsByte == (0x02 | 0x10))
        #expect(state.encoded()[8] == 0xFF && state.encoded()[9] == 0xFF, "cue_index = 0xFFFF")
        #expect(state.encoded().count == 16, "empty title → bare header")
        state.isDrillMode = false
        state.isAbLoopActive = false
        #expect(state.flagsByte == 0)
    }

    @Test
    func stateDecodesRoundTrip() throws {
        let state = RemoteState(
            isPlaying: true,
            isDrillMode: true,
            currentCueNeedsWork: false,
            isAudioOnly: false,
            isAbLoopActive: true,
            step: 4,
            subtitleMode: 1,
            passCount: 99,
            passTarget: 100,
            cueIndex: 234,
            cueTotal: 500,
            drillCount: 6,
            rateX100: 75,
            title: "뉴스 클립 12"
        )
        let decoded = try #require(RemoteState.decode(state.encoded()))
        #expect(decoded == state)
    }

    @Test
    func stateDecodeRejectsMalformedBytes() {
        #expect(RemoteState.decode([UInt8](repeating: 0, count: 15)) == nil, "short header")
        #expect(
            RemoteState.decode([0x02] + [UInt8](repeating: 0, count: 20)) == nil,
            "wrong version"
        )
        // A title_len that lies about the payload.
        var lying = [UInt8](repeating: 0, count: 16)
        lying[0] = 0x01
        lying[15] = 48
        #expect(RemoteState.decode(lying) == nil)
    }

    @Test
    func stateTitleTruncatesSafelyAtThe48ByteCap() {
        // 17 CJK characters = 51 UTF-8 bytes → exactly 16 survive.
        let longTitle = "가나다라마바사아자차카타파하거너더"
        let state = RemoteState(
            isPlaying: false, isDrillMode: false, currentCueNeedsWork: false,
            isAudioOnly: false, isAbLoopActive: false,
            step: 1, subtitleMode: 0, passCount: 0, passTarget: 100,
            cueIndex: nil, cueTotal: 0, drillCount: 0, rateX100: 100, title: longTitle
        )
        let bytes = state.encoded()
        #expect(bytes[15] == 48, "title_len hits the cap exactly")
        #expect(bytes.count == 16 + 48)
        #expect(String(decoding: bytes[16...], as: UTF8.self) == "가나다라마바사아자차카타파하거너")
    }

    @Test
    func stateTitleRespectsThe20ByteMTUCapWithoutSplittingCodePoints() throws {
        // With the default ATT budget (20 bytes), a 4-byte title room
        // survives — one CJK char (3 bytes) fits, the second is cut
        // whole, never mid-code-point.
        let state = RemoteState(
            isPlaying: false, isDrillMode: false, currentCueNeedsWork: false,
            isAudioOnly: false, isAbLoopActive: false,
            step: 1, subtitleMode: 0, passCount: 0, passTarget: 100,
            cueIndex: nil, cueTotal: 0, drillCount: 0, rateX100: 100,
            title: "你好世界Episode"
        )
        let bytes = state.encoded(maxWriteLength: 20)
        #expect(bytes.count <= 20, "the packet fits one GATT write")
        #expect(bytes[15] == 3, "one whole CJK char")
        #expect(String(decoding: bytes[16...], as: UTF8.self) == "你")
        // The decode side agrees, byte for byte.
        let decoded = try #require(RemoteState.decode(bytes))
        #expect(decoded.title == "你")
    }

    @Test
    func stateRateAndStepClampIntoTheWireRange() {
        #expect(RemoteState.rateCode(0.25) == 50, "rates clamp up to 50")
        #expect(RemoteState.rateCode(3.0) == 200, "rates clamp down to 200")
        #expect(RemoteState.rateCode(1.75) == 175)
        #expect(RemoteState.rateCode(0.755) == 76, "rounds to the nearest ×100")
        let state = RemoteState(
            isPlaying: false, isDrillMode: false, currentCueNeedsWork: false,
            isAudioOnly: false, isAbLoopActive: false,
            step: 9, subtitleMode: 7, passCount: 0, passTarget: 100,
            cueIndex: nil, cueTotal: 0, drillCount: 0, rateX100: 250, title: ""
        )
        #expect(state.step == 5, "step clamps to the canonical 1…5")
        #expect(state.subtitleMode == 3, "subtitle mode clamps to 0…3")
        #expect(state.rateX100 == 200, "rate clamps to 50…200")
    }

    // MARK: - SeqDeduplicator

    @Test
    func seqDeduplicatorSuppressesImmediateReDeliveries() {
        var dedup = SeqDeduplicator()
        let first = dedup.accept(0x10)
        #expect(first, "first delivery is fresh")
        let repeatDelivery = dedup.accept(0x10)
        #expect(!repeatDelivery, "the same seq again is a duplicate")
        let next = dedup.accept(0x11)
        #expect(next, "the next seq is fresh")
        let nextRepeat = dedup.accept(0x11)
        #expect(!nextRepeat)
    }

    @Test
    func seqDeduplicatorWraps255ToZeroAsFresh() {
        var dedup = SeqDeduplicator()
        for seq in UInt8(250)...255 {
            let accepted = dedup.accept(seq)
            #expect(accepted)
        }
        let wrapped = dedup.accept(0)
        #expect(wrapped, "u8 wrap-around is a new command, not a duplicate")
        let wrappedRepeat = dedup.accept(0)
        #expect(!wrappedRepeat)
        let next = dedup.accept(1)
        #expect(next)
    }

    @Test
    func seqDeduplicatorAgesOldSeqsOutOfTheWindowButResetsOnReconnect() {
        var dedup = SeqDeduplicator()
        let first = dedup.accept(0x01)
        #expect(first)
        // Push the window far past 1.
        for seq in UInt8(10)...(10 + UInt8(SeqDeduplicator.windowSize)) {
            _ = dedup.accept(seq)
        }
        let agedOut = dedup.accept(0x01)
        #expect(agedOut, "an aged-out seq is no longer remembered")
        // A rebooted remote restarts at 0 even right after high seqs.
        dedup.reset()
        let restarted = dedup.accept(0x00)
        #expect(restarted)
    }

    // MARK: - Command routing (fake transport → real session)

    @Test
    func togglePlayPauseFlipsTheTransport() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        #expect(session.playback.state != .playing)

        deliver(transport, seq: 1, .togglePlayPause)

        #expect(session.isPlaying, "playback went live")
        await Fixtures.waitUntil {
            lastState(transport)?.isPlaying == true
        }
        let state = try #require(lastState(transport))
        #expect(state.flagsByte & RemoteState.flagPlaying != 0, "the STATE push carries it")
    }

    @Test
    func encoderSpinStepsTheCueExactlyThreeTimes() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        // Cues: (1…4), (5.5…7.25), (8…10) — three detents from the top.
        deliver(transport, seq: 1, .nextCue(steps: 3))

        #expect(session.playback.currentTime == 8.0)
        #expect(session.activeCueIndex == 2)
        // The playhead crossed three lines — three pocket signals, in order.
        let crossed = transport.writtenFeedbackData
            .compactMap { RemoteFeedback.decode($0) }
            .filter { $0.kind == .lineCross }
        #expect(crossed.map(\.cueIndex) == [0, 1, 2])
        // The STATE snapshot rode along with the final cue index.
        await Fixtures.waitUntil { lastState(transport)?.cueIndex == 2 }
    }

    @Test
    func cueSteppingRespectsDrillMode() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        session.seek(to: 1.0) // Cue 0 is active.
        _ = session.viewModel.setDrillMode(true)

        deliver(transport, seq: 1, .nextCue(steps: 1))
        #expect(session.playback.abLoop.drillCueIndex == 1, "in Drill mode a cue step advances the drill line")

        deliver(transport, seq: 2, .prevCue(steps: 1))
        #expect(session.playback.abLoop.drillCueIndex == 0, "and back — the drill line retreated")
    }

    @Test
    func duplicateSeqNeverDoubleFires() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        deliver(transport, seq: 5, .nextCue(steps: 1))
        deliver(transport, seq: 5, .nextCue(steps: 1))

        #expect(session.playback.currentTime == 1.0, "the re-delivery was dropped by seq")
    }

    @Test
    func toggleDrillLocksTheLoopAndAcks() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        session.seek(to: 1.0)

        deliver(transport, seq: 1, .toggleDrill)

        #expect(session.viewModel.isDrillMode)
        #expect(session.playback.abLoop.drillCueIndex == 0)
        let ack = try #require(lastFeedback(transport))
        #expect(ack.kind == .commandAck)
        #expect(ack.cueIndex == nil)
        await Fixtures.waitUntil { lastState(transport)?.isDrillMode == true }
        // Toggling off is just as clean.
        deliver(transport, seq: 2, .toggleDrill)
        #expect(!session.viewModel.isDrillMode)
    }

    @Test
    func toggleNeedsWorkMarksTheActiveCueAndAcks() async throws {
        let (remote, transport, session, core) = try await makeRemote()
        session.seek(to: 1.0) // Cue 0 active.

        deliver(transport, seq: 1, .toggleNeedsWork)

        await Fixtures.waitUntil { session.viewModel.lines[0]?.needsWork == true }
        #expect(lastFeedback(transport)?.kind == .commandAck)
        #expect(session.viewModel.needsWorkEntries.count == 1)
        // Persisted through the core seam, like the on-screen toggle.
        let clip = try await Fixtures.firstClip(of: core)
        await Fixtures.waitUntil {
            let lines = try? await core.getLineProgress(videoId: clip.id)
            return lines?.contains { $0.cueIndex == 0 && $0.needsWork } == true
        }
    }

    @Test
    func cycleSpeedStepsTheRateLadderBothWaysAndAcks() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        #expect(session.playback.rate == 1.0)

        deliver(transport, seq: 1, .cycleSpeed(delta: 1))
        #expect(session.playback.rate == 1.25, "one detent faster")
        #expect(lastFeedback(transport)?.kind == .commandAck)
        await Fixtures.waitUntil { lastState(transport)?.rateX100 == 125 }

        deliver(transport, seq: 2, .cycleSpeed(delta: -1))
        #expect(session.playback.rate == 1.0, "one detent slower")

        // Spinning past the ladder's edge simply holds the extreme.
        deliver(transport, seq: 3, .cycleSpeed(delta: -10))
        #expect(session.playback.rate == 0.5)
        deliver(transport, seq: 4, .cycleSpeed(delta: 10))
        #expect(session.playback.rate == 2.0)
    }

    @Test
    func cycleSubtitleModeRotatesAndAcks() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        #expect(session.viewModel.subtitleMode == .target, "Step 4 advises Target")

        deliver(transport, seq: 1, .cycleSubtitleMode)

        #expect(session.viewModel.subtitleMode == .dual)
        #expect(lastFeedback(transport)?.kind == .commandAck)
        await Fixtures.waitUntil { lastState(transport)?.subtitleMode == 3 }
    }

    @Test
    func advanceAbLoopWalksTheManualStateMachineAndAcks() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        session.seek(to: 1.0)
        let loop = session.playback.abLoop
        #expect(loop.status == .idle)

        deliver(transport, seq: 1, .advanceAbLoop)
        #expect(loop.status == .aSet, "first press arms A")
        #expect(lastFeedback(transport)?.kind == .commandAck)

        deliver(transport, seq: 2, .advanceAbLoop)
        #expect(loop.status == .abSet, "second arms B")

        deliver(transport, seq: 3, .advanceAbLoop)
        #expect(loop.isLooping, "third starts the loop")
        await Fixtures.waitUntil { lastState(transport)?.isAbLoopActive == true }

        deliver(transport, seq: 4, .advanceAbLoop)
        #expect(loop.status == .idle, "fourth clears it back to idle")
    }

    @Test
    func advanceAbLoopNeverTouchesTheLoopWhileDrilling() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        session.seek(to: 1.0)
        _ = session.viewModel.setDrillMode(true)

        deliver(transport, seq: 1, .advanceAbLoop)

        #expect(session.viewModel.isDrillMode, "the drill loop is left alone")
        #expect(lastFeedback(transport)?.kind == .commandAck, "the press still acked")
    }

    @Test
    func adjustPassNudgesTheCountAndAcks() async throws {
        let (remote, transport, session, core) = try await makeRemote(passCount: 5)

        deliver(transport, seq: 1, .adjustPass(delta: 1))

        await Fixtures.waitUntil { session.viewModel.passCount == 6 }
        #expect(lastFeedback(transport)?.kind == .commandAck)
        // The route's Pass write is a detached task — wait for the core
        // to agree before reading it back.
        await Fixtures.waitUntil {
            let clips = try? await core.listClips()
            return clips?.first?.passCount == 6
        }
        let persisted = try await core.listClips()
        #expect(persisted[0].passCount == 6, "persisted through the core seam")
        await Fixtures.waitUntil { lastState(transport)?.passCount == 6 }

        deliver(transport, seq: 2, .adjustPass(delta: -1))
        await Fixtures.waitUntil { session.viewModel.passCount == 5 }
    }

    @Test
    func requestStateSyncRepushesEvenIdenticalBytes() async throws {
        let (remote, transport, _, _) = try await makeRemote()
        // Let the quiet post-attach pushes settle.
        await Fixtures.waitUntil { !transport.writtenStateData.isEmpty }
        let settledCount = transport.writtenStateData.count
        let settledBytes = transport.writtenStateData.last

        deliver(transport, seq: 1, .requestStateSync)

        await Fixtures.waitUntil {
            transport.writtenStateData.count == settledCount + 1
        }
        #expect(
            transport.writtenStateData.last == settledBytes,
            "identical bytes are still re-pushed — a sync is a sync"
        )
    }

    @Test
    func malformedAndStaleCommandsAreDroppedQuietly() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        let before = session.playback.currentTime

        transport.deliverRaw([0x02, 0x01, 0x01, 0x00]) // wrong version
        transport.deliverRaw([0x01, 0x01]) // too short
        transport.deliverRaw([0x01, 0x01, 0x0B, 0x00]) // unknown opcode
        #expect(session.playback.currentTime == before)
    }

    // MARK: - Outbound STATE on mutations

    @Test
    func statePushesOnPlaybackAndCockpitMutationsWithoutCommands() async throws {
        let (remote, transport, session, _) = try await makeRemote(passCount: 3)

        // A plain UI-driven play (no remote command involved).
        session.play()
        await Fixtures.waitUntil { lastState(transport)?.isPlaying == true }

        // A view-model Pass adjustment.
        await session.viewModel.adjustPass(by: 2)
        await Fixtures.waitUntil { lastState(transport)?.passCount == 5 }

        // A subtitle-mode rotation.
        session.viewModel.cycleSubtitleMode()
        await Fixtures.waitUntil { lastState(transport)?.subtitleMode == 3 }
    }

    @Test
    func stateStaysQuietWhileDisconnectedThenSpeaksOnConnect() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let transport = RecordingBleRemoteTransport()
        let container = Fixtures.makeTestContainer(core: core, remoteTransport: transport)
        let session = CompanionPlayerSession(container: container)
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        let remote = RemoteController(container: container, transport: transport)
        remote.attach(session: session)

        session.play()
        session.seek(to: 1.0)
        await Fixtures.waitUntil { session.activeCueIndex == 0 }
        #expect(transport.writtenStateData.isEmpty, "nothing goes on air while disconnected")
        #expect(transport.writtenFeedbackData.isEmpty)

        transport.reportState(.connected(name: "JoJo Remote", batteryPercent: nil))
        await Fixtures.waitUntil { !transport.writtenStateData.isEmpty }
        let state = try #require(lastState(transport))
        #expect(state.isPlaying)
        #expect(state.cueIndex == 0, "the fresh connect snapshot carries the live truth")
    }

    @Test
    func connectionStateAndBatteryTrackTheTransport() async throws {
        let (remote, transport, _, _) = try await makeRemote()
        #expect(remote.connectionState == .connected(name: "JoJo Remote", batteryPercent: 87))
        #expect(remote.batteryPercent == 87)

        transport.reportBattery(64)
        #expect(remote.batteryPercent == 64)
        #expect(
            remote.connectionState == .connected(name: "JoJo Remote", batteryPercent: 64),
            "the connected case carries the fresh battery too"
        )

        transport.reportState(.disconnected)
        #expect(!remote.isConnected)
        #expect(remote.batteryPercent == nil)
    }

    // MARK: - Pocket feedback on playback events

    @Test
    func lineCrossingsPushLineCrossFeedback() async throws {
        let (remote, transport, session, _) = try await makeRemote()

        session.seek(to: 1.0) // → cue 0
        session.seek(to: 8.0) // → cue 2 (crossing cue 1 on the way is a seek, not a pass)

        let feedbacks = transport.writtenFeedbackData.compactMap { RemoteFeedback.decode($0) }
        #expect(feedbacks.last?.kind == .lineCross)
        #expect(feedbacks.last?.cueIndex == 2)
        await Fixtures.waitUntil { lastState(transport)?.cueIndex == 2 }
    }

    @Test
    func needsWorkCueCrossingsPushTheDistinctNeedsWorkFeedback() async throws {
        // Cue 1 is pre-marked 待加强.
        let (remote, transport, session, _) = try await makeRemote(needsWorkCue: 1)

        session.seek(to: 5.5)

        let feedback = try #require(lastFeedback(transport))
        #expect(feedback.kind == .needsWorkCue)
        #expect(feedback.cueIndex == 1)
        await Fixtures.waitUntil { lastState(transport)?.currentCueNeedsWork == true }
    }

    @Test
    func drillWrapsPushDrillWrapFeedback() async throws {
        let (remote, transport, session, _) = try await makeRemote()
        session.seek(to: 1.0)
        _ = session.viewModel.setDrillMode(true) // Locks cue 0 (1.0…4.0).

        // The lock's jump lands (a tick behind B clears the pending
        // jump), then the playhead runs to B — the loop wraps: one rep.
        session.playback.processTick(1.1)
        session.playback.processTick(3.6)

        let feedback = try #require(lastFeedback(transport))
        #expect(feedback.kind == .drillWrap)
        #expect(feedback.cueIndex == 0)
    }

    @Test
    func earnedPassesPushPassIncrementedFeedbackAndState() async throws {
        // Step 5 arms the whole-clip Pass tracker.
        let (remote, transport, session, _) = try await makeRemote(step: .byEar)

        // A substantially continuous play-through: every cue seen, no
        // tainting jump, then the clip ends.
        session.playback.processTick(1.0)
        session.playback.processTick(2.0)
        session.playback.processTick(6.0)
        session.playback.processTick(9.0)
        session.playback.handleEnded()

        await Fixtures.waitUntil {
            transport.writtenFeedbackData
                .compactMap { RemoteFeedback.decode($0) }
                .contains { $0.kind == .passIncremented }
        }
        await Fixtures.waitUntil { lastState(transport)?.passCount == 1 }
    }

    // MARK: - Coordinator wiring

    @Test
    func coordinatorAttachAndDetachRideThePlayerLifecycle() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let transport = RecordingBleRemoteTransport()
        let coordinator = CompanionCoordinator(
            container: Fixtures.makeTestContainer(core: core, remoteTransport: transport)
        )
        await coordinator.reloadLibrary()
        // The root view's one-time .task — the remote coordinator exists
        // (and installs its callbacks) before any link can come up.
        await coordinator.bootstrapRemote()
        transport.reportState(.connected(name: "JoJo Remote", batteryPercent: nil))

        let clip = try await Fixtures.firstClip(of: core)
        await coordinator.openClip(clip)
        #expect(coordinator.remote.session != nil, "the remote mirrors the open cockpit")
        await Fixtures.waitUntil { !transport.writtenStateData.isEmpty }

        coordinator.dismissPlayer()
        #expect(coordinator.remote.session == nil, "dismissed player detaches the remote")
    }

    @Test
    func bootstrapStartsScanningOnlyWhenAutoConnectWasPersisted() async throws {
        let core = try await Fixtures.makeClientWithClip()
        try await core.setSetting(key: RemoteController.autoConnectSettingKey, value: "true")
        let transport = RecordingBleRemoteTransport()
        let coordinator = CompanionCoordinator(
            container: Fixtures.makeTestContainer(core: core, remoteTransport: transport)
        )

        await coordinator.bootstrapRemote()

        #expect(transport.isScanning)
        #expect(coordinator.remote.autoConnect)

        // And the quiet default: no preference → no scan.
        let offTransport = RecordingBleRemoteTransport()
        let offCore = try await Fixtures.makeClientWithClip()
        let offCoordinator = CompanionCoordinator(
            container: Fixtures.makeTestContainer(core: offCore, remoteTransport: offTransport)
        )
        await offCoordinator.bootstrapRemote()
        #expect(!offTransport.isScanning)
        #expect(!offCoordinator.remote.autoConnect)
    }

    @Test
    func setAutoConnectPersistsAndDrivesTheTransport() async throws {
        let core = try await Fixtures.makeClientWithClip()
        let transport = RecordingBleRemoteTransport()
        let container = Fixtures.makeTestContainer(core: core, remoteTransport: transport)
        let remote = RemoteController(container: container, transport: transport)

        await remote.setAutoConnect(true)

        #expect(remote.autoConnect)
        #expect(transport.autoReconnect)
        #expect(transport.isScanning)
        let persisted = try await core.getSetting(key: RemoteController.autoConnectSettingKey)
        #expect(persisted == "true")

        await remote.setAutoConnect(false)
        #expect(!transport.isScanning)
        #expect(try await core.getSetting(key: RemoteController.autoConnectSettingKey) == "false")
    }
}
