import Foundation
import JoJoKit

// MARK: - Snapshot & metadata (pure)

/// One moment of the lock-screen / Control Center Now Playing card.
public struct NowPlayingSnapshot: Equatable, Sendable {
    /// The Clip title.
    public let title: String
    /// The Step + Pass line — "Step 5 · 12/100".
    public let subtitle: String
    /// Seconds elapsed (already clamped into 0…duration).
    public let elapsed: Double
    /// Total seconds (never negative).
    public let duration: Double
    /// 0 when paused, the actual playback rate when playing.
    public let rate: Double
    public let isPlaying: Bool

    public init(
        title: String,
        subtitle: String,
        elapsed: Double,
        duration: Double,
        rate: Double,
        isPlaying: Bool
    ) {
        self.title = title
        self.subtitle = subtitle
        self.elapsed = elapsed
        self.duration = duration
        self.rate = rate
        self.isPlaying = isPlaying
    }
}

/// The pure metadata mapping: Clip + 100LS state → `NowPlayingSnapshot`,
/// with elapsed clamped into bounds and the rate reading 0 whenever
/// playback isn't live.
public enum NowPlayingMetadataBuilder {

    /// "Step 5 · 12/100" — the quiet 100LS position line.
    public static func stepPassLine(
        step: StudyStep,
        passCount: Int,
        passTarget: Int
    ) -> String {
        "Step \(step.rawValue) · \(passCount)/\(passTarget)"
    }

    public static func makeSnapshot(
        clipTitle: String,
        step: StudyStep,
        passCount: Int,
        passTarget: Int,
        elapsed: Double,
        duration: Double,
        isPlaying: Bool,
        rate: Double
    ) -> NowPlayingSnapshot {
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        let safeElapsed = elapsed.isFinite ? min(max(0, elapsed), safeDuration) : 0
        let resolvedRate = isPlaying ? max(0, rate) : 0
        return NowPlayingSnapshot(
            title: clipTitle,
            subtitle: stepPassLine(step: step, passCount: passCount, passTarget: passTarget),
            elapsed: safeElapsed,
            duration: safeDuration,
            rate: resolvedRate,
            isPlaying: isPlaying
        )
    }
}

// MARK: - Remote commands (pure mapping)

/// One remote media command (lock screen / Control Center / AirPods /
/// headset button), abstracted from `MPRemoteCommandCenter` so the
/// routing is testable on the host.
public enum RemoteCommandEvent: Equatable, Sendable {
    case play
    case pause
    case togglePlayPause
    /// Next subtitle cue — or the next Drill line while drilling
    /// (`PlaybackController.stepToNextCue` already knows the difference).
    case nextTrack
    /// Previous subtitle cue — or the previous Drill line while drilling.
    case previousTrack
    case changePlaybackPosition(seconds: Double)
}

/// Receives translated remote commands. `CompanionPlayerSession` conforms
/// and drives the `PlayerViewModel`'s playback engine.
@MainActor
public protocol RemoteCommandSink: AnyObject {
    func remoteCommand(_ command: RemoteCommandEvent)
}

/// Maps abstract events onto a sink, weakly — commands that arrive after
/// the player session went away simply drop.
@MainActor
public final class RemoteCommandRouter {
    private weak var sink: (any RemoteCommandSink)?

    public init(sink: any RemoteCommandSink) {
        self.sink = sink
    }

    public func handle(_ event: RemoteCommandEvent) {
        sink?.remoteCommand(event)
    }
}

// MARK: - Publishing / registering seams

@MainActor
public protocol NowPlayingPublishing: AnyObject, Sendable {
    /// Publishes the snapshot to the system Now Playing card.
    func publish(_ snapshot: NowPlayingSnapshot)
    /// Clears the card (when leaving the player).
    func clear()
}

@MainActor
public protocol RemoteCommandRegistering: AnyObject, Sendable {
    /// Hooks lock-screen / headset commands to the router.
    func registerCommands(with router: RemoteCommandRouter)
    func unregisterCommands()
}

// MARK: - Recording controller (host tests / previews)

/// Cross-platform stand-in: records what would be published and which
/// router was registered. The macOS host default and the test double.
@MainActor
public final class RecordingNowPlayingController: NowPlayingPublishing, RemoteCommandRegistering {

    public private(set) var lastSnapshot: NowPlayingSnapshot?
    public private(set) var publishedCount = 0
    public private(set) var isRegistered = false
    public private(set) var registeredRouter: RemoteCommandRouter?

    nonisolated public init() {}

    public func publish(_ snapshot: NowPlayingSnapshot) {
        lastSnapshot = snapshot
        publishedCount += 1
    }

    public func clear() {
        lastSnapshot = nil
    }

    public func registerCommands(with router: RemoteCommandRouter) {
        isRegistered = true
        registeredRouter = router
    }

    public func unregisterCommands() {
        isRegistered = false
        registeredRouter = nil
    }
}

// MARK: - The real iOS controller

#if os(iOS)
import MediaPlayer

/// The real lock-screen / headset bridge: `MPNowPlayingInfoCenter` for the
/// rich metadata (title, "Step 5 · 12/100", elapsed / duration / rate) and
/// `MPRemoteCommandCenter` for play / pause / toggle / next / previous /
/// position — routed through the pure `RemoteCommandRouter` onto the
/// `CompanionPlayerSession`.
@MainActor
public final class IOSNowPlayingController: NowPlayingPublishing, RemoteCommandRegistering {

    private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []

    nonisolated public init() {}

    public func publish(_ snapshot: NowPlayingSnapshot) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: snapshot.title,
            MPMediaItemPropertyArtist: "JoJo Listen",
            MPMediaItemPropertyAlbumTitle: snapshot.subtitle,
            MPMediaItemPropertyPlaybackDuration: snapshot.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: snapshot.elapsed,
            // 0 when paused, the actual rate when playing — the lock screen
            // uses this to run its own progress clock.
            MPNowPlayingInfoPropertyPlaybackRate: snapshot.rate,
        ]
    }

    public func clear() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    public func registerCommands(with router: RemoteCommandRouter) {
        let center = MPRemoteCommandCenter.shared()
        unregisterCommands()

        commandTargets.append((center.playCommand, center.playCommand.addTarget { _ in
            MainActor.assumeIsolated { router.handle(.play) }
            return .success
        }))
        commandTargets.append((center.pauseCommand, center.pauseCommand.addTarget { _ in
            MainActor.assumeIsolated { router.handle(.pause) }
            return .success
        }))
        commandTargets.append((center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { _ in
            MainActor.assumeIsolated { router.handle(.togglePlayPause) }
            return .success
        }))
        commandTargets.append((center.nextTrackCommand, center.nextTrackCommand.addTarget { _ in
            MainActor.assumeIsolated { router.handle(.nextTrack) }
            return .success
        }))
        commandTargets.append((center.previousTrackCommand, center.previousTrackCommand.addTarget { _ in
            MainActor.assumeIsolated { router.handle(.previousTrack) }
            return .success
        }))
        commandTargets.append((center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { event in
            if let positionEvent = event as? MPChangePlaybackPositionCommandEvent {
                MainActor.assumeIsolated {
                    router.handle(.changePlaybackPosition(seconds: positionEvent.positionTime))
                }
            }
            return .success
        }))
    }

    public func unregisterCommands() {
        for (command, target) in commandTargets {
            command.removeTarget(target)
        }
        commandTargets.removeAll()
    }
}
#endif
