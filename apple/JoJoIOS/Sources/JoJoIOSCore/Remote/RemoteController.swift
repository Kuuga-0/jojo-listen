import Foundation
import Observation
import JoJoKit

/// The BLE Remote coordinator — the bridge between the **JoJo Remote**
/// (M5Stack DinMeter over `BleRemoteTransport`) and the 100LS cockpit
/// (`CompanionPlayerSession` / `PlayerViewModel`).
///
/// Inbound: every CMD packet is version-checked, de-duplicated by its
/// rolling `seq` byte, and routed onto the very same transport paths the
/// on-screen controls use — play/pause, cue stepping (which respects
/// Drill mode), Drill / Needs-work / speed / subtitle / A–B loop / Pass
/// toggles, and a full STATE sync on request. The six toggle-style
/// commands each earn a `CommandAck` blink back.
///
/// Outbound: the full `RemoteState` snapshot is pushed (coalesced to one
/// write per runloop hop, byte-identical writes suppressed) whenever the
/// Clip, playing state, Step, Pass, SubtitleMode, Drill, Needs-work, cue
/// index, or rate moves; and the pocket feedback pulses (`LineCross`,
/// `NeedsWorkCue`, `DrillWrap`, `PassIncremented`) ride in lockstep with
/// the session's own cue-crossing / drill-wrap / pass-earned events.
@MainActor
@Observable
public final class RemoteController {

    /// The persisted auto-connect preference key (core settings store).
    public static let autoConnectSettingKey = "remote_auto_connect"

    // MARK: - Observable readouts (Settings sheet / player pill bindings)

    public private(set) var connectionState: RemoteConnectionState = .disconnected
    /// The remote's battery percent, nil while unknown.
    public private(set) var batteryPercent: Int?
    /// Whether the remote should find its way back on its own. Set via
    /// `setAutoConnect(_:)` — persisted through the core settings store.
    public private(set) var autoConnect = false

    public var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    // MARK: - Dependencies

    public let container: CompanionContainer
    public let transport: any BleRemoteTransport

    // MARK: - Private

    private(set) weak var session: CompanionPlayerSession?
    private var seqDedup = SeqDeduplicator()
    /// Byte-identical STATE writes are never spammed onto the air.
    private var lastPushedStateBytes: Data?
    private var isStatePushScheduled = false
    private var isForcedPushPending = false

    public init(container: CompanionContainer, transport: any BleRemoteTransport) {
        self.container = container
        self.transport = transport
        transport.onStateChange = { [weak self] state in
            self?.handleStateChange(state)
        }
        transport.onCommandData = { [weak self] data in
            self?.handleCommandData(data)
        }
        transport.onBatteryLevel = { [weak self] percent in
            self?.handleBatteryLevel(percent)
        }
    }

    // MARK: - Lifecycle

    /// Loads the persisted auto-connect preference and, when enabled,
    /// starts scanning. Called once when the scene comes alive
    /// (`bootstrapRemote()`), before any player session exists.
    public func bootstrap() async {
        if let raw = try? await container.core.getSetting(key: Self.autoConnectSettingKey) {
            autoConnect = raw == "true"
        }
        transport.autoReconnect = autoConnect
        if autoConnect {
            transport.startScanning()
        }
    }

    /// Persists the auto-connect preference and applies it immediately:
    /// on → scan right now; off → stop an in-flight scan (a live link
    /// stays until the user disconnects by hand).
    public func setAutoConnect(_ enabled: Bool) async {
        autoConnect = enabled
        transport.autoReconnect = enabled
        try? await container.core.setSetting(
            key: Self.autoConnectSettingKey,
            value: enabled ? "true" : "false"
        )
        if enabled {
            transport.startScanning()
        } else if !isConnected {
            transport.stopScanning()
        }
    }

    /// Starts a user-initiated scan + connect (the Settings sheet's
    /// Connect action).
    public func connectNow() {
        transport.startScanning()
    }

    /// User-initiated disconnect — stays down until the next Connect.
    public func disconnectNow() {
        transport.stopScanning()
        transport.disconnect()
    }

    // MARK: - Session bridging

    /// Binds the coordinator to the live player session (the coordinator
    /// wires the transport callbacks, the session's pocket-signal hooks,
    /// and the observable-state tracking; detaching restores everything).
    public func attach(session: CompanionPlayerSession) {
        detach()
        self.session = session

        // Pocket-signal hooks — in lockstep with the session's own
        // cue-crossing / drill-wrap / pass-earned events.
        session.onCueCrossed = { [weak self] cueIndex, needsWork in
            self?.sessionDidCrossCue(cueIndex, needsWork: needsWork)
        }
        session.onDrillWrap = { [weak self] cueIndex in
            self?.sessionDidWrapDrill(cueIndex)
        }
        session.onPassEarned = { [weak self] in
            self?.sessionDidEarnPass()
        }

        observeSessionChanges()
        scheduleStatePush(force: true)
    }

    /// Unbinds the session (player dismissed) — the hooks come off the
    /// session and the link itself stays quiet but connected.
    public func detach() {
        if let session {
            session.onCueCrossed = nil
            session.onDrillWrap = nil
            session.onPassEarned = nil
        }
        session = nil
    }

    // MARK: - Connection plumbing

    private func handleStateChange(_ state: RemoteConnectionState) {
        connectionState = state
        switch state {
        case .connected(_, let battery):
            // A (re)connected remote may have rebooted — its seq restarts.
            seqDedup.reset()
            batteryPercent = battery
            lastPushedStateBytes = nil
            scheduleStatePush(force: true)
        case .disconnected:
            batteryPercent = nil
            // The next link re-broadcasts everything from scratch.
            lastPushedStateBytes = nil
        case .connecting, .scanning:
            batteryPercent = nil
        }
    }

    private func handleBatteryLevel(_ percent: Int) {
        let clamped = min(max(percent, 0), 100)
        batteryPercent = clamped
        if case .connected(let name, _) = connectionState {
            connectionState = .connected(name: name, batteryPercent: clamped)
        }
    }

    // MARK: - Inbound CMD routing

    private func handleCommandData(_ data: Data) {
        guard let packet = RemoteCommandPacket.decode(data) else { return }
        guard seqDedup.accept(packet.seq) else { return }
        route(packet.command)
    }

    /// One hands-free command onto the exact paths the on-screen
    /// controls use. The six toggle-style commands each answer with a
    /// `CommandAck`; everything else speaks through the STATE push that
    /// follows.
    private func route(_ command: RemoteCommand) {
        guard let session else { return }
        let viewModel = session.viewModel
        switch command {
        case .togglePlayPause:
            session.togglePlayPause()
        case .nextCue(let steps):
            stepCue(steps: max(1, steps), forward: true)
        case .prevCue(let steps):
            stepCue(steps: max(1, steps), forward: false)
        case .toggleDrill:
            _ = viewModel.setDrillMode(!viewModel.isDrillMode)
            sendFeedback(kind: .commandAck)
        case .toggleNeedsWork:
            Task { await viewModel.toggleNeedsWork() }
            sendFeedback(kind: .commandAck)
        case .cycleSpeed(let delta):
            adjustRate(by: delta)
            sendFeedback(kind: .commandAck)
        case .cycleSubtitleMode:
            viewModel.cycleSubtitleMode()
            sendFeedback(kind: .commandAck)
        case .advanceAbLoop:
            advanceAbLoop()
            sendFeedback(kind: .commandAck)
        case .adjustPass(let delta):
            Task { await viewModel.adjustPass(by: delta) }
            sendFeedback(kind: .commandAck)
        case .requestStateSync:
            scheduleStatePush(force: true)
        }
        scheduleStatePush()
    }

    /// Steps the cue `steps` times — `PlaybackController`'s stepping
    /// already knows Drill mode means advancing / retreating the drill
    /// line by hand instead.
    private func stepCue(steps: Int, forward: Bool) {
        guard let session else { return }
        for _ in 0..<steps {
            if forward {
                session.stepToNextCue()
            } else {
                session.stepToPreviousCue()
            }
        }
    }

    /// One detent on the rate ladder, clamped at both ends (a remote
    /// that spins past the edge simply holds the extreme).
    private func adjustRate(by delta: Int) {
        guard let session else { return }
        let playback = session.playback
        let rates = playback.configuration.rates
        guard !rates.isEmpty else { return }
        let current =
            rates.firstIndex(of: playback.rate)
            ?? rates.firstIndex(where: { $0 == 1.0 })
            ?? 0
        let next = min(max(current + delta, 0), rates.count - 1)
        playback.setRate(rates[next])
    }

    /// Advances the manual A–B loop by hand, one state at a time:
    /// idle → A set → A+B armed → looping → cleared (idling again).
    /// While drilling, the loop is the drill's — the knob does nothing.
    private func advanceAbLoop() {
        guard let session else { return }
        let loop = session.playback.abLoop
        guard !loop.isDrillMode else { return }
        switch loop.status {
        case .idle:
            session.viewModel.setAPoint()
        case .aSet:
            session.viewModel.setBPoint()
        case .abSet:
            session.viewModel.toggleLooping()
        case .looping:
            session.viewModel.clearLoop()
        }
    }

    // MARK: - Outbound pocket signals

    private func sessionDidCrossCue(_ cueIndex: Int, needsWork: Bool) {
        sendFeedback(kind: needsWork ? .needsWorkCue : .lineCross, cueIndex: cueIndex)
        scheduleStatePush()
    }

    private func sessionDidWrapDrill(_ cueIndex: Int?) {
        sendFeedback(kind: .drillWrap, cueIndex: cueIndex)
        scheduleStatePush()
    }

    private func sessionDidEarnPass() {
        sendFeedback(kind: .passIncremented, cueIndex: nil)
        scheduleStatePush()
    }

    /// One FEEDBACK packet onto the air — only while the link is up.
    private func sendFeedback(kind: RemoteFeedbackKind, cueIndex: Int? = nil) {
        guard isConnected else { return }
        transport.writeFeedback(Data(RemoteFeedback(kind: kind, cueIndex: cueIndex).encoded))
    }

    // MARK: - Outbound STATE snapshot

    /// The current cockpit state as the remote renders it.
    public func makeRemoteState() -> RemoteState? {
        guard let session, let clip = session.viewModel.clip else { return nil }
        let viewModel = session.viewModel
        let playback = session.playback
        return RemoteState(
            isPlaying: session.isPlaying,
            isDrillMode: viewModel.isDrillMode,
            currentCueNeedsWork: viewModel.activeLineNeedsWork,
            isAudioOnly: playback.isAudioOnly,
            isAbLoopActive: playback.abLoop.isLooping,
            step: UInt8(viewModel.step.rawValue),
            subtitleMode: Self.subtitleModeCode(viewModel.subtitleMode),
            passCount: UInt16(clamping: viewModel.passCount),
            passTarget: UInt16(clamping: viewModel.passTarget),
            cueIndex: session.activeCueIndex.map { UInt16(clamping: $0) },
            cueTotal: UInt16(clamping: viewModel.targetTrack?.cues.count ?? 0),
            drillCount: UInt16(clamping: viewModel.currentLineDrillCount),
            rateX100: RemoteState.rateCode(playback.rate),
            title: clip.fileName
        )
    }

    private static func subtitleModeCode(_ mode: SubtitleMode) -> UInt8 {
        switch mode {
        case .off: return 0
        case .native: return 1
        case .target: return 2
        case .dual: return 3
        }
    }

    /// Coalesces a STATE push to one write per runloop hop (a burst of
    /// mutations — loading a Clip, a seek, a mode flip — becomes one
    /// packet), with `force` riding through the dedup for RequestStateSync
    /// and fresh connects.
    private func scheduleStatePush(force: Bool = false) {
        if force {
            isForcedPushPending = true
        }
        guard !isStatePushScheduled else { return }
        isStatePushScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isStatePushScheduled = false
            let forced = self.isForcedPushPending
            self.isForcedPushPending = false
            self.pushState(force: forced)
        }
    }

    private func pushState(force: Bool = false) {
        guard isConnected, let state = makeRemoteState() else { return }
        let bytes = Data(state.encoded(maxWriteLength: transport.maxWriteLength))
        if !force, bytes == lastPushedStateBytes { return }
        lastPushedStateBytes = bytes
        transport.writeState(bytes)
    }

    // MARK: - Observable-state tracking

    /// Watches the session's @Observable readouts (and the view model's
    /// 100LS state) for the STATE-relevant mutations, re-registering on
    /// every change — every resulting notification coalesces into one
    /// deduped STATE write via `scheduleStatePush`.
    private func observeSessionChanges() {
        guard let session else { return }
        let viewModel = session.viewModel
        withObservationTracking {
            _ = session.isPlaying
            _ = session.activeCueIndex
            _ = viewModel.clip?.fileName
            _ = viewModel.step
            _ = viewModel.passCount
            _ = viewModel.passTarget
            _ = viewModel.subtitleMode
            _ = viewModel.isDrillMode
            _ = viewModel.activeLineNeedsWork
            _ = viewModel.currentLineDrillCount
            _ = viewModel.targetTrack?.cues.count
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeSessionChanges()
                self.scheduleStatePush()
            }
        }
    }
}
