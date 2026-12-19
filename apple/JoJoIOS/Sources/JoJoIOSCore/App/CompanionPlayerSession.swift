import Foundation
import JoJoKit

/// The live player-screen engine: JoJoKit's `PlayerViewModel` (100LS
/// state, subtitle tracks, LLM analysis) wired to the iOS Companion's
/// pocket integrations — the background audio session, lock-screen Now
/// Playing, remote commands, and pocket haptics — plus the observable
/// playback readouts the Cockpit renders.
///
/// Every OS integration enters through a protocol from the container, so
/// the whole object runs identically under host unit tests with the
/// recording stand-ins.
@MainActor
@Observable
public final class CompanionPlayerSession: RemoteCommandSink {

    // MARK: - Observable readouts (Cockpit bindings)

    public private(set) var elapsed: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var isPlaying = false
    public private(set) var activeCueIndex: Int?

    // MARK: - Models

    public let container: CompanionContainer
    /// JoJoKit's 100LS cockpit model — Step, Pass, drill, loops, analysis.
    public let viewModel: PlayerViewModel
    /// The playback engine (`viewModel.playback`), for direct transport.
    public var playback: PlaybackController { viewModel.playback }

    // MARK: - Private

    private var hapticPolicy = HapticCuePolicy()
    private var publishTask: Task<Void, Never>?
    private var lastPublishedHalfSecond = -1
    private var router: RemoteCommandRouter?

    // MARK: - Pocket-signal hooks (the BLE JoJo Remote rides here)

    /// Fired at every cue crossing, after the haptic policy — the BLE
    /// Remote's `LineCross` / `NeedsWorkCue` pocket feedback rides here
    /// in lockstep with what the learner feels.
    public var onCueCrossed: ((_ cueIndex: Int, _ needsWork: Bool) -> Void)?
    /// Fired when the A–B / Drill loop wraps B → A — one repetition
    /// completed on the locked line (nil for a manual loop).
    public var onDrillWrap: ((_ cueIndex: Int?) -> Void)?
    /// Fired when the Step-5 tracker earned a whole-clip Pass.
    public var onPassEarned: (() -> Void)?

    public init(container: CompanionContainer) {
        self.container = container
        self.viewModel = PlayerViewModel(core: container.core, secrets: container.secrets)
    }

    // MARK: - Lifecycle

    /// Enters the player for a Clip: loads the 100LS state, wires every
    /// pocket integration, activates the background audio session,
    /// registers remote commands, and publishes the first snapshot.
    public func start(clip: ClipSummary) async {
        hapticPolicy.reset()
        lastPublishedHalfSecond = -1

        await viewModel.load(clip: clip)
        elapsed = playback.currentTime
        duration = playback.duration
        isPlaying = playback.state == .playing
        activeCueIndex = playback.activeCueIndex

        wirePlaybackCallbacks()
        wireAudioSession()

        // Seed the persisted haptics preference (a core setting — the
        // user preference toggle from the Settings sheet).
        if let raw = try? await container.core.getSetting(key: CompanionHaptics.settingKey) {
            container.haptics.hapticsEnabled = raw == "true"
        }

        let router = RemoteCommandRouter(sink: self)
        self.router = router
        container.nowPlaying.registerCommands(with: router)

        await container.audioSession.activate()
        publishNowPlaying()

        // The Now Playing clock: catches pauses that stop the AVFoundation
        // ticks (e.g. the analysis flow pausing in the view model) and
        // keeps the lock screen honest while the screen is off.
        publishTask = Task { [weak self] in
            while true {
                guard let self, !Task.isCancelled else { return }
                self.refreshClock()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Leaves the player: unregisters commands, clears the Now Playing
    /// card, deactivates the session, and saves the pocket position for
    /// the commute.
    public func stop() {
        publishTask?.cancel()
        publishTask = nil
        router = nil
        container.nowPlaying.clear()
        container.nowPlaying.unregisterCommands()
        Task { [container] in
            await container.audioSession.deactivate()
        }
        if let clip = viewModel.clip {
            let position = playback.currentTime
            let rate = playback.rate
            Task { [container] in
                try? await container.core.saveProgress(
                    videoId: clip.id,
                    positionSeconds: position,
                    playbackRate: rate
                )
            }
        }
    }

    // MARK: - Player surface (Audio / Video)

    /// The stage posture — the shells suppress the video layer entirely
    /// in the audio-only pocket posture (`CONTEXT.md` "Audio-only").
    public func applySurface(_ surface: CompanionCoordinator.PlayerSurface) {
        playback.setAudioOnly(surface == .audio)
    }

    // MARK: - Transport (view + remote commands share one path)

    public func play() { remoteCommand(.play) }
    public func pause() { remoteCommand(.pause) }
    public func togglePlayPause() { remoteCommand(.togglePlayPause) }
    public func stepToNextCue() { remoteCommand(.nextTrack) }
    public func stepToPreviousCue() { remoteCommand(.previousTrack) }
    public func seek(to seconds: Double) {
        remoteCommand(.changePlaybackPosition(seconds: seconds))
    }

    /// Jumps straight to a cue (Needs-work review taps).
    public func seekToCue(index: Int) {
        viewModel.seekToCue(index: index)
        elapsed = playback.currentTime
        publishIfStale()
    }

    /// The Needs-work (待加强) entries, in playhead order.
    public var needsWorkEntries: [(cueIndex: Int, line: LineProgress)] {
        viewModel.needsWorkEntries
    }

    /// Segmented tokens for the active cue — the subtitle stage's tappable
    /// words.
    public var activeCueTokens: [WordToken] {
        cueTokens(at: activeCueIndex)
    }

    /// Tokens for any cue (the analysis context needs the same segmentation).
    public func cueTokens(at cueIndex: Int?) -> [WordToken] {
        guard let cueIndex,
              let cues = viewModel.targetTrack?.cues,
              cues.indices.contains(cueIndex)
        else { return [] }
        return viewModel.tokens(for: cues[cueIndex])
    }

    /// Cleaned text of a cue (Needs-work list rows).
    public func cueText(at cueIndex: Int) -> String {
        guard let cues = viewModel.targetTrack?.cues, cues.indices.contains(cueIndex) else {
            return ""
        }
        return cues[cueIndex].text
    }

    // MARK: - RemoteCommandSink

    /// One lock-screen / headset command, mapped cleanly onto the
    /// playback engine: play / pause / toggle, next & previous subtitle
    /// cue (which in Drill mode advance & retreat the drill line), and
    /// position seeking.
    public func remoteCommand(_ command: RemoteCommandEvent) {
        switch command {
        case .play:
            playback.play()
        case .pause:
            playback.pause()
        case .togglePlayPause:
            playback.togglePlayPause()
        case .nextTrack:
            playback.stepToNextCue()
        case .previousTrack:
            playback.stepToPreviousCue()
        case .changePlaybackPosition(let seconds):
            playback.seek(to: max(0, seconds))
        }
        elapsed = playback.currentTime
        syncPlayingState()
    }

    // MARK: - Cue crossings (haptics + stage tracking)

    /// The playhead entered a subtitle line: track it for the stage and
    /// fire the pocket haptic — a light pulse for a normal line, the
    /// distinct double pulse for a Needs-work line.
    public func cueCrossed(index: Int, needsWork: Bool) {
        activeCueIndex = index
        if let pattern = hapticPolicy.decide(
            cueIndex: index,
            needsWork: needsWork,
            hapticsEnabled: container.haptics.hapticsEnabled
        ) {
            container.haptics.fire(pattern)
        }
        onCueCrossed?(index, needsWork)
    }

    // MARK: - Wiring

    private func wirePlaybackCallbacks() {
        // Chain after PlayerViewModel's own wiring (it tracks
        // activeLineNeedsWork); the session adds stage + haptics.
        let existingOnCueChanged = playback.onCueChanged
        playback.onCueChanged = { [weak self] index, cue, needsWork in
            existingOnCueChanged?(index, cue, needsWork)
            self?.cueCrossed(index: index, needsWork: needsWork)
        }
        playback.onTick = { [weak self] time in
            self?.playbackTicked(time: time)
        }
        playback.onEnded = { [weak self] in
            self?.playbackEnded()
        }
        playback.abLoop.onLoopWrap = { [weak self] cueIndex in
            self?.onDrillWrap?(cueIndex)
        }
        // Chain after PlayerViewModel's own wiring (it records the
        // earned Pass); the session announces it to the pocket signals.
        let existingOnPassCompleted = playback.onPassCompleted
        playback.onPassCompleted = { [weak self] in
            existingOnPassCompleted?()
            self?.onPassEarned?()
        }
    }

    private func wireAudioSession() {
        let audioSession = container.audioSession
        audioSession.isPlayingProvider = { [weak self] in
            self?.playback.state == .playing
        }
        audioSession.onPlaybackShouldPause = { [weak self] in
            self?.playback.pause()
            self?.syncPlayingState()
        }
        audioSession.onPlaybackShouldResume = { [weak self] in
            self?.playback.play()
            self?.syncPlayingState()
        }
    }

    private func playbackTicked(time: Double) {
        elapsed = time
        if playback.duration > 0 {
            duration = playback.duration
        }
        let playing = playback.state == .playing
        if playing != isPlaying {
            isPlaying = playing
            publishNowPlaying()
        }
        publishIfStale()
    }

    private func playbackEnded() {
        isPlaying = false
        publishNowPlaying()
    }

    private func refreshClock() {
        elapsed = playback.currentTime
        if playback.duration > 0 {
            duration = playback.duration
        }
        isPlaying = playback.state == .playing
        publishIfStale()
    }

    private func syncPlayingState() {
        isPlaying = playback.state == .playing
        elapsed = playback.currentTime
        publishNowPlaying()
    }

    /// Publishes at most once per half-second of playback (plus on every
    /// state flip) — quiet, like everything else.
    private func publishIfStale() {
        let bucket = Int(elapsed * 2)
        guard bucket != lastPublishedHalfSecond else { return }
        lastPublishedHalfSecond = bucket
        publishNowPlaying()
    }

    private func publishNowPlaying() {
        guard let clip = viewModel.clip else { return }
        let snapshot = NowPlayingMetadataBuilder.makeSnapshot(
            clipTitle: clip.fileName,
            step: viewModel.step,
            passCount: viewModel.passCount,
            passTarget: viewModel.passTarget,
            elapsed: elapsed,
            duration: duration,
            isPlaying: isPlaying,
            rate: playback.rate
        )
        container.nowPlaying.publish(snapshot)
    }
}
