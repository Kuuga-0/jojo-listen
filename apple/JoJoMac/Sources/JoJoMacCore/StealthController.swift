import Foundation
import JoJoKit

// MARK: - Snapshot

/// The exact state captured the instant Panic engages — everything the
/// boss-key must put back, untouched (`CONTEXT.md`: "restores the exact
/// prior Surface, position, and Step").
public struct StealthSnapshot: Equatable, Sendable {
    public let surface: MacSurface
    public let frame: CGRect
    public let wasVisible: Bool
    public let wasPlaying: Bool
    public let wasMuted: Bool
    /// The Step marker the learner was on (advisory; restored as-found).
    public let priorStep: StudyStep
    public let wasClickThrough: Bool
    /// Panic engaged from inside Audio-only: the exact restore returns to
    /// ghost mode (window hidden, audio-only active) rather than
    /// resurrecting the window.
    public let wasAudioOnly: Bool

    public init(
        surface: MacSurface,
        frame: CGRect,
        wasVisible: Bool,
        wasPlaying: Bool,
        wasMuted: Bool,
        priorStep: StudyStep,
        wasClickThrough: Bool,
        wasAudioOnly: Bool
    ) {
        self.surface = surface
        self.frame = frame
        self.wasVisible = wasVisible
        self.wasPlaying = wasPlaying
        self.wasMuted = wasMuted
        self.priorStep = priorStep
        self.wasClickThrough = wasClickThrough
        self.wasAudioOnly = wasAudioOnly
    }
}

// MARK: - Seams

/// The window side of the stealth seam — `WindowSurfaceController`
/// conforms; the unit tests fake it.
@MainActor
public protocol CovertWindow: AnyObject {
    var surfaceForSnapshot: MacSurface { get }
    var frameForSnapshot: CGRect { get }
    var isWindowVisible: Bool { get }
    var isClickThroughActive: Bool { get }
    /// Instantly removes the window from screen (`orderOut`).
    func hideForStealth()
    /// Puts the window back exactly as snapshotted.
    func restoreFromStealth(surface: MacSurface, frame: CGRect, clickThrough: Bool)
}

/// The playback side of the stealth seam — the shared `PlaybackController`
/// bridges via `PlayerCovertAdapter`; the unit tests fake it.
@MainActor
public protocol CovertPlayback: AnyObject {
    var isPlaying: Bool { get }
    var isMuted: Bool { get }
    var currentStep: StudyStep { get }
    var isAudioOnlyActive: Bool { get }
    func pausePlayback()
    func resumePlayback()
    func setPlaybackMuted(_ muted: Bool)
    func setAudioOnly(_ audioOnly: Bool)
}

// MARK: - PlayerCovertAdapter

/// Bridges the shared JoJoKit `PlaybackController` onto `CovertPlayback`
/// — the only place the macOS shell couples the stealth state machine to
/// AVFoundation.
@MainActor
public final class PlayerCovertAdapter: CovertPlayback {

    private let playback: PlaybackController
    private let stepProvider: @MainActor () -> StudyStep

    public init(playback: PlaybackController, stepProvider: @escaping @MainActor () -> StudyStep) {
        self.playback = playback
        self.stepProvider = stepProvider
    }

    public var isPlaying: Bool { playback.state == .playing }
    public var isMuted: Bool { playback.isMuted }
    public var currentStep: StudyStep { stepProvider() }
    public var isAudioOnlyActive: Bool { playback.isAudioOnly }

    public func pausePlayback() { playback.pause() }
    public func resumePlayback() { playback.play() }

    public func setPlaybackMuted(_ muted: Bool) {
        if muted != playback.isMuted {
            playback.toggleMuted()
        }
    }

    public func setAudioOnly(_ audioOnly: Bool) {
        playback.setAudioOnly(audioOnly)
    }
}

// MARK: - StealthController

/// The covert-study coordinator: **Panic** (boss-key) and **Audio-only**
/// (ghost) — the two states where the window is deliberately gone
/// (`CONTEXT.md`).
///
/// - Panic: instantly hides every Surface, pauses playback, and mutes.
///   Pressing it again (or a tray click) restores the exact prior
///   Surface, frame, mute state — and resumes only if the user had it
///   playing, never an unexpected auto-resume.
/// - Audio-only: hides the window and suppresses video while **audio
///   keeps playing** — distinct from Panic by contract.
@MainActor
public final class StealthController {

    /// Where the window goes when the ghost lifts.
    public struct AudioOnlyReturn: Equatable, Sendable {
        public let surface: MacSurface
        public let frame: CGRect
        public let clickThrough: Bool

        public init(surface: MacSurface, frame: CGRect, clickThrough: Bool) {
            self.surface = surface
            self.frame = frame
            self.clickThrough = clickThrough
        }
    }

    public private(set) var panicSnapshot: StealthSnapshot?
    public private(set) var audioOnlyReturn: AudioOnlyReturn?

    public var isPanicked: Bool { panicSnapshot != nil }
    public var isAudioOnlyActive: Bool { audioOnlyReturn != nil }

    private let window: any CovertWindow
    private let playback: any CovertPlayback

    public init(window: any CovertWindow, playback: any CovertPlayback) {
        self.window = window
        self.playback = playback
    }

    // MARK: - Panic (boss-key)

    /// Panic toggles: engages when clear, restores exactly when engaged.
    /// Returns the new panicked state.
    @discardableResult
    public func togglePanic() -> Bool {
        if isPanicked {
            restoreFromPanic()
            return false
        }
        engagePanic()
        return true
    }

    /// The boss-key: snapshot → hide → pause → mute. Instant, silent,
    /// always safe — even from inside ghost mode.
    public func engagePanic() {
        guard !isPanicked else { return }
        let wasAudioOnly = playback.isAudioOnlyActive
        // From ghost mode the window is already hidden; the snapshot must
        // carry the *ghost's own* return state so the restore lands back in
        // ghost mode, not on a resurrected window.
        let returnState = audioOnlyReturn
        let surface = wasAudioOnly
            ? (returnState?.surface ?? window.surfaceForSnapshot)
            : window.surfaceForSnapshot
        let frame = wasAudioOnly
            ? (returnState?.frame ?? window.frameForSnapshot)
            : window.frameForSnapshot
        let clickThrough = wasAudioOnly
            ? (returnState?.clickThrough ?? false)
            : window.isClickThroughActive

        panicSnapshot = StealthSnapshot(
            surface: surface,
            frame: frame,
            wasVisible: window.isWindowVisible,
            wasPlaying: playback.isPlaying,
            wasMuted: playback.isMuted,
            priorStep: playback.currentStep,
            wasClickThrough: clickThrough,
            wasAudioOnly: wasAudioOnly
        )
        window.hideForStealth()
        playback.pausePlayback()
        playback.setPlaybackMuted(true)
    }

    /// Restores the exact prior state: Surface, frame, click-through,
    /// mute — and playback only if the user had it playing before the
    /// boss walked by (never an unexpected auto-resume).
    public func restoreFromPanic() {
        guard let snapshot = panicSnapshot else { return }
        panicSnapshot = nil

        if snapshot.wasAudioOnly {
            // Return to ghost: window stays hidden, audio-only stays armed.
            playback.setPlaybackMuted(snapshot.wasMuted)
            if snapshot.wasPlaying {
                playback.resumePlayback()
            }
        } else {
            if snapshot.wasVisible {
                window.restoreFromStealth(
                    surface: snapshot.surface,
                    frame: snapshot.frame,
                    clickThrough: snapshot.wasClickThrough
                )
            }
            playback.setPlaybackMuted(snapshot.wasMuted)
            if snapshot.wasPlaying {
                playback.resumePlayback()
            }
        }
    }

    // MARK: - Audio-only (ghost)

    /// Ghost toggles: engages when clear, lifts when active. Returns the
    /// new audio-only state.
    @discardableResult
    public func toggleAudioOnly() -> Bool {
        if isAudioOnlyActive {
            exitAudioOnly()
            return false
        }
        engageAudioOnly()
        return true
    }

    /// Zero visible window, audio keeps playing — the deliberate stealth
    /// study state (Step-1 blind listening, Step-5 by-ear shadowing).
    public func engageAudioOnly() {
        guard !isAudioOnlyActive else { return }

        // From Panic: go straight back to ghost — no window flash, no
        // surprise. The user asked for sound-without-window, so the audio
        // resumes exactly as the panic snapshot had it.
        if isPanicked, let snapshot = panicSnapshot {
            panicSnapshot = nil
            audioOnlyReturn = AudioOnlyReturn(
                surface: snapshot.surface,
                frame: snapshot.frame,
                clickThrough: snapshot.wasClickThrough
            )
            playback.setAudioOnly(true)
            playback.setPlaybackMuted(snapshot.wasMuted)
            if snapshot.wasPlaying {
                playback.resumePlayback()
            }
            return
        }

        audioOnlyReturn = AudioOnlyReturn(
            surface: window.surfaceForSnapshot,
            frame: window.frameForSnapshot,
            clickThrough: window.isClickThroughActive
        )
        window.hideForStealth()
        playback.setAudioOnly(true)
        // Playback is deliberately untouched: ghost mode keeps playing.
    }

    /// Lifts the ghost: the window returns smoothly to its prior Surface,
    /// frame, and click-through posture; video rendering resumes.
    public func exitAudioOnly() {
        guard let back = audioOnlyReturn else { return }
        audioOnlyReturn = nil
        playback.setAudioOnly(false)
        window.restoreFromStealth(surface: back.surface, frame: back.frame, clickThrough: back.clickThrough)
    }

    // MARK: - Tray entry

    /// The tray icon's primary click: lifts whichever stealth state is
    /// engaged. Returns true when a stealth restore happened (the caller
    /// then skips the plain popover toggle).
    @discardableResult
    public func restoreAnyStealth() -> Bool {
        if isPanicked {
            restoreFromPanic()
            return true
        }
        if isAudioOnlyActive {
            exitAudioOnly()
            return true
        }
        return false
    }
}
