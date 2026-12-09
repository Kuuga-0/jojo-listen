import AVFoundation
import Foundation

/// Holds an opaque observer token in a Sendable box so the nonisolated
/// deinit can reach it (Swift 6 deinit-isolation rules).
private final class ObserverTokenBox: @unchecked Sendable {
    let token: Any
    init(_ token: Any) { self.token = token }
}

/// The shared playback engine — an `@MainActor` wrapper over `AVPlayer`
/// for both the macOS shell and the iOS Companion.
///
/// Capabilities:
/// - local file playback (`URL(fileURLWithPath:)`),
/// - play / pause / toggle, seek, step prev / next subtitle cue,
/// - playback rate cycler (0.5×…2×), mute / unmute,
/// - **audio-only** (ghost) flag — the shells suppress the video layer /
///   window while audio keeps playing (`CONTEXT.md`: distinct from Panic),
/// - **A–B & Drill loop enforcement** on ~50 ms periodic ticks, via the
///   pure `AbLoopController`,
/// - **Step-5 Pass tracking** via the pure `PassTracker` (ADR-0001),
/// - `onCueChanged` line-cross callback carrying `needsWork`, so iOS
///   haptics and lock-screen metadata can react cleanly.
///
/// All timing logic flows through `processTick(_:)` / `seek(to:)` /
/// `handleEnded()` — the same entry points the AVFoundation observers use
/// and the same ones the unit tests drive, so the logic is exercised
/// without a real player.
@MainActor
public final class PlaybackController {

    public struct Configuration: Sendable {
        /// Periodic observer cadence — fine enough that loop boundaries at
        /// 0.5× are never missed.
        public var tickInterval: Double = 0.05
        public var rates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
        public init() {}
    }

    public enum PlaybackState: String, Equatable, Sendable {
        case idle
        case playing
        case paused
        case ended
    }

    public let configuration: Configuration

    /// The A–B / Drill loop state machine. Drive it via this controller's
    /// `setAPoint` / `setBPoint` / drill passthroughs so seeks stay in
    /// sync with the tracker.
    public let abLoop = AbLoopController()

    /// The Step-5 Pass tracker (ADR-0001). Recreated when cues change.
    public private(set) var passTracker: PassTracker

    /// The underlying player. Shells attach their video layer — and skip
    /// attaching it entirely while `isAudioOnly` is set.
    public private(set) var player = AVPlayer()

    public private(set) var state: PlaybackState = .idle
    public private(set) var isAudioOnly = false
    public private(set) var isMuted = false
    public private(set) var rate: Double = 1.0
    public private(set) var currentTime: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var cues: [SubtitleCue] = []
    public private(set) var activeCueIndex: Int?

    /// Line-cross callback: `(cueIndex, cue, needsWork)`. Fired when the
    /// playhead enters a new subtitle line.
    public var onCueChanged: ((_ index: Int, _ cue: SubtitleCue, _ needsWork: Bool) -> Void)?

    /// Raw time tick, for scrubbers and the mono time readouts.
    public var onTick: ((_ time: Double) -> Void)?

    /// The clip reached its end (whatever the tracker concluded).
    public var onEnded: (() -> Void)?

    /// The tracker concluded this play-through earned a Step-5 Pass.
    public var onPassCompleted: (() -> Void)?

    /// Media duration became known.
    public var onDurationResolved: ((_ duration: Double) -> Void)?

    /// Resolves per-line state so `onCueChanged` can carry `needsWork`.
    public var lineStateResolver: ((_ cueIndex: Int) -> LineProgress?)?

    private var timeObserverToken: ObserverTokenBox?
    private var endedObserver: ObserverTokenBox?

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.passTracker = PassTracker(cues: [])
    }

    deinit {
        if let timeObserverToken {
            player.removeTimeObserver(timeObserverToken.token)
        }
        if let endedObserver {
            NotificationCenter.default.removeObserver(endedObserver.token)
        }
    }

    // MARK: - Loading

    /// Loads a local media file and prepares the observers.
    public func load(fileURLPath: String) {
        removeObservers()
        let item = AVPlayerItem(url: URL(fileURLWithPath: fileURLPath))
        player.replaceCurrentItem(with: item)
        player.actionAtItemEnd = .pause
        state = item.isPlayableNow ? .paused : .idle
        currentTime = 0
        duration = 0
        activeCueIndex = nil
        addObservers(for: item)
    }

    /// Supplies the Target-track cues for stepping, the active-line
    /// callback, and the Pass tracker's coverage denominator.
    public func setCues(_ newCues: [SubtitleCue]) {
        cues = newCues
        abLoop.updateCues(newCues)
        let enabled = passTracker.isEnabled
        passTracker = PassTracker(cues: newCues, isEnabled: enabled)
        updateActiveCue()
    }

    /// Engages / disengages Step-5 Pass tracking (the caller does this
    /// only while the Clip's current Step is 5).
    public func setPassTrackingEnabled(_ enabled: Bool) {
        passTracker.setEnabled(enabled)
    }

    public var isPassTrackingEnabled: Bool {
        passTracker.isEnabled
    }

    // MARK: - Transport

    public func play() {
        guard player.currentItem != nil else { return }
        if state == .ended {
            // A new play-through starts from the top.
            seek(to: 0)
        }
        player.isMuted = isMuted
        player.rate = Float(rate)
        state = .playing
    }

    public func pause() {
        guard player.currentItem != nil else { return }
        player.pause()
        state = .paused
    }

    public func togglePlayPause() {
        state == .playing ? pause() : play()
    }

    // MARK: - Rate / mute / audio-only

    public func setRate(_ newRate: Double) {
        guard configuration.rates.contains(newRate) else { return }
        rate = newRate
        if state == .playing {
            player.rate = Float(newRate)
        }
    }

    /// Steps through the configured rate ladder (0.5 → 0.75 → … → 2.0).
    public func cycleRate() {
        guard !configuration.rates.isEmpty else { return }
        let index = configuration.rates.firstIndex(of: rate) ?? 0
        let next = configuration.rates[(index + 1) % configuration.rates.count]
        setRate(next)
    }

    public func toggleMuted() {
        isMuted.toggle()
        player.isMuted = isMuted
    }

    /// Audio-only (ghost): zero visible window, audio keeps playing.
    /// The shells suppress every surface and skip attaching the video
    /// layer; playback itself is untouched.
    public func setAudioOnly(_ audioOnly: Bool) {
        isAudioOnly = audioOnly
    }

    // MARK: - Seeking

    /// Seeks the playhead. Updates local time state immediately so cue
    /// stepping works even before AVFoundation confirms the seek, and
    /// feeds the Step-5 tracker (a rewind to ≤1 s resets the play-through;
    /// a forward jump over 10 s taints it — ADR-0001).
    public func seek(to time: Double) {
        let target = max(0, time)
        currentTime = target
        passTracker.noteSeek(to: target)
        if player.currentItem != nil {
            let cmTime = CMTime(seconds: target, preferredTimescale: 600)
            player.seek(
                to: cmTime,
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
        }
        updateActiveCue()
    }

    /// Steps to the next subtitle cue (in Drill mode: advances the drill
    /// line by hand). Returns false at the last cue.
    @discardableResult
    public func stepToNextCue() -> Bool {
        guard !cues.isEmpty else { return false }
        if abLoop.isDrillMode {
            return apply(abLoop.advanceDrillLine())
        }
        guard let next = cues.firstCue(after: currentTime) else { return false }
        seek(to: next.startTime)
        return true
    }

    /// Steps to the previous subtitle cue — restarting the current line
    /// when it is more than a second in (in Drill mode: retreats the
    /// drill line by hand).
    @discardableResult
    public func stepToPreviousCue() -> Bool {
        guard !cues.isEmpty else { return false }
        if abLoop.isDrillMode {
            return apply(abLoop.retreatDrillLine())
        }
        if let index = activeCueIndex, cues.indices.contains(index) {
            let cue = cues[index]
            if currentTime - cue.startTime > Self.cueRestartThreshold {
                seek(to: cue.startTime)
                return true
            }
            if index > 0 {
                seek(to: cues[index - 1].startTime)
                return true
            }
            seek(to: cue.startTime)
            return true
        }
        if let first = cues.first, currentTime < first.startTime {
            seek(to: first.startTime)
            return true
        }
        return false
    }

    /// Jumps straight to a cue by index (Needs-work review taps).
    public func seekToCue(index: Int) {
        guard cues.indices.contains(index) else { return }
        seek(to: cues[index].startTime)
    }

    /// How far into a line a step-previous restarts the line instead of
    /// jumping back one more line.
    public static let cueRestartThreshold: Double = 1.0

    // MARK: - Manual A–B passthroughs

    public func setAPoint() {
        abLoop.setAPoint(currentTime)
    }

    public func setBPoint() {
        abLoop.setBPoint(currentTime)
    }

    @discardableResult
    public func toggleLooping() -> Bool {
        if abLoop.isLooping {
            abLoop.stopLoop()
            return false
        }
        guard let command = abLoop.startLoop() else { return false }
        apply(command)
        return true
    }

    public func clearLoop() {
        abLoop.clearLoop()
    }

    /// Recalls a saved loop: re-arms A/B and starts looping immediately.
    public func recall(loop: AbLoop) {
        clearLoop()
        abLoop.setAPoint(loop.startTime)
        abLoop.setBPoint(loop.endTime)
        if let command = abLoop.startLoop() {
            apply(command)
        }
    }

    // MARK: - Drill passthroughs

    /// Enters Step-4 Drill mode, auto-locking the loop to the active line.
    /// Returns false when there is no active line to lock to.
    @discardableResult
    public func setDrillMode(_ on: Bool) -> Bool {
        guard let command = abLoop.setDrillMode(on, activeCueIndex: activeCueIndex) else {
            return false
        }
        apply(command)
        return true
    }

    // MARK: - Tick / ended entry points

    /// One periodic-observer tick. Also the test entry point: driving
    /// ticks by hand exercises loop enforcement, cue tracking, and the
    /// Pass tracker identically to live playback.
    public func processTick(_ time: Double) {
        guard time.isFinite else { return }
        let clamped = max(0, time)
        passTracker.notePlaybackTime(clamped)
        if let command = abLoop.tick(currentTime: clamped) {
            apply(command)
        } else {
            currentTime = clamped
        }
        resolveDurationIfNeeded()
        updateActiveCue()
        onTick?(currentTime)
    }

    /// The clip played to its end. Evaluates the Step-5 play-through
    /// (ADR-0001) and reports a Pass via `onPassCompleted` when it counts.
    public func handleEnded() {
        player.pause()
        state = .ended
        if passTracker.evaluateAtClipEnd() {
            onPassCompleted?()
        }
        onEnded?()
    }

    // MARK: - Private

    @discardableResult
    private func apply(_ command: AbLoopCommand?) -> Bool {
        guard let command else { return false }
        switch command {
        case .jumpTo(let target):
            seek(to: target)
        }
        return true
    }

    private func updateActiveCue() {
        let index = cues.index(at: currentTime)
        guard index != activeCueIndex else { return }
        activeCueIndex = index
        if let index, cues.indices.contains(index) {
            let cue = cues[index]
            let needsWork = lineStateResolver?(index)?.needsWork ?? false
            onCueChanged?(index, cue, needsWork)
        }
    }

    private func resolveDurationIfNeeded() {
        guard let seconds = player.currentItem?.duration.seconds,
              seconds.isFinite,
              seconds > 0,
              seconds != duration
        else { return }
        duration = seconds
        onDurationResolved?(seconds)
    }

    private func addObservers(for item: AVPlayerItem) {
        let interval = CMTime(
            seconds: configuration.tickInterval,
            preferredTimescale: CMTimeScale(600)
        )
        let token = player.addPeriodicTimeObserver(
            forInterval: interval,
            queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            MainActor.assumeIsolated {
                self?.processTick(seconds)
            }
        }
        timeObserverToken = ObserverTokenBox(token)

        endedObserver = ObserverTokenBox(NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleEnded()
            }
        })
    }

    private func removeObservers() {
        if let timeObserverToken {
            player.removeTimeObserver(timeObserverToken.token)
            self.timeObserverToken = nil
        }
        if let endedObserver {
            NotificationCenter.default.removeObserver(endedObserver.token)
            self.endedObserver = nil
        }
    }
}

private extension AVPlayerItem {
    /// Best-effort readiness hint for initial state labeling; real
    /// readiness arrives asynchronously via the status KVO we deliberately
    /// avoid (the observers here are time-based only).
    var isPlayableNow: Bool { duration.seconds.isFinite }
}
