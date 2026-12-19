import Foundation

// MARK: - Events & actions (pure, cross-platform)

/// Why the audio route changed, abstracted from
/// `AVAudioSession.RouteChangeReason` so the decision logic runs in host
/// unit tests identically to the real notification path.
public enum AudioRouteEvent: Equatable, Sendable {
    /// Headphones / Bluetooth device disconnected mid-commute — playback
    /// must pause cleanly rather than blast from the speaker.
    case oldDeviceUnavailable
    /// A new output became available.
    case newDeviceAvailable
    /// Category / mode changed.
    case categoryChange
    /// Anything else — informational only.
    case unknown
}

/// An audio interruption (a call, Siri, another app claiming audio).
public enum AudioInterruptionEvent: Equatable, Sendable {
    case began
    case ended(shouldResume: Bool)
    case unknown
}

/// What the shell should do about playback in response to a session event.
public enum AudioSessionAction: Equatable, Sendable {
    case pausePlayback
    case resumePlayback
}

// MARK: - Interruption policy (pure, tested)

/// The decision core for route changes and audio interruptions:
/// - `.oldDeviceUnavailable` (headphones unplugged) pauses playback
///   cleanly, once.
/// - `.began` pauses and remembers whether audio was live; a later
///   `.ended(shouldResume: true)` resumes **only** when it was.
public struct InterruptionPolicy: Sendable {

    public private(set) var wasPlayingWhenInterrupted: Bool?

    public init() {}

    public mutating func handleRouteChange(_ event: AudioRouteEvent) -> [AudioSessionAction] {
        switch event {
        case .oldDeviceUnavailable:
            return [.pausePlayback]
        case .newDeviceAvailable, .categoryChange, .unknown:
            return []
        }
    }

    public mutating func handleInterruption(
        _ event: AudioInterruptionEvent,
        isPlaying: Bool
    ) -> [AudioSessionAction] {
        switch event {
        case .began:
            wasPlayingWhenInterrupted = isPlaying
            return isPlaying ? [.pausePlayback] : []
        case .ended(let shouldResume):
            let resume = shouldResume && wasPlayingWhenInterrupted == true
            wasPlayingWhenInterrupted = nil
            return resume ? [.resumePlayback] : []
        case .unknown:
            return []
        }
    }
}

// MARK: - AudioSessionControlling

/// The audio-session seam. The real implementation (`IOSAudioSessionManager`,
/// `#if os(iOS)`) drives `AVAudioSession`; host tests and previews use
/// `StubAudioSessionController`, which shares the same dispatch path.
@MainActor
public protocol AudioSessionControlling: AnyObject, Sendable {
    /// Fired when a route change demands a pause (headphones disconnected).
    var onPlaybackShouldPause: (@MainActor @Sendable () -> Void)? { get set }
    /// Fired when an interruption ends and playback should resume.
    var onPlaybackShouldResume: (@MainActor @Sendable () -> Void)? { get set }
    /// Reports whether audio is live — read when an interruption begins.
    var isPlayingProvider: (@MainActor @Sendable () -> Bool)? { get set }
    /// Configures + activates the session and starts observing routes and
    /// interruptions.
    func activate() async
    /// Deactivates the session and stops observing.
    func deactivate() async
    /// Feed path for translated route-change events (unit tests + the
    /// iOS notification observer use the same entry point).
    func handleRouteChange(_ event: AudioRouteEvent)
    /// Feed path for translated interruption events.
    func handleInterruption(_ event: AudioInterruptionEvent)
}

// MARK: - Shared dispatch (cross-platform)

/// Everything except the raw `AVAudioSession` / `NotificationCenter` work
/// lives here, so the pause/resume semantics are identical on the device
/// and under host unit tests.
@MainActor
open class BaseAudioSessionController: AudioSessionControlling {

    public var onPlaybackShouldPause: (@MainActor @Sendable () -> Void)?
    public var onPlaybackShouldResume: (@MainActor @Sendable () -> Void)?
    public var isPlayingProvider: (@MainActor @Sendable () -> Bool)?

    private var policy = InterruptionPolicy()

    nonisolated public init() {}

    public func handleRouteChange(_ event: AudioRouteEvent) {
        apply(policy.handleRouteChange(event))
    }

    public func handleInterruption(_ event: AudioInterruptionEvent) {
        let isPlaying = isPlayingProvider?() ?? false
        apply(policy.handleInterruption(event, isPlaying: isPlaying))
    }

    public func activate() async {}
    public func deactivate() async {}

    private func apply(_ actions: [AudioSessionAction]) {
        for action in actions {
            switch action {
            case .pausePlayback: onPlaybackShouldPause?()
            case .resumePlayback: onPlaybackShouldResume?()
            }
        }
    }
}

/// The cross-platform stand-in for previews, host tests, and any non-iOS
/// build — no-op session, real dispatch. Tracks activation so tests can
/// assert the activate/deactivate lifecycle.
public class StubAudioSessionController: BaseAudioSessionController {
    public private(set) var isActive = false

    public override func activate() async { isActive = true }
    public override func deactivate() async { isActive = false }
}

// MARK: - The real iOS session

#if os(iOS)
import AVFoundation

/// The real Companion audio session. Playback must survive the commute:
/// category `.playback` + mode `.spokenAudio` with Bluetooth options keeps
/// the Clip running with the screen locked or the app backgrounded
/// (`UIBackgroundModes = ["audio"]` in Info.plist), route changes pause
/// cleanly when headphones disconnect, and interruptions
/// (call / Siri) pause then resume through the shared `InterruptionPolicy`.
@MainActor
public final class IOSAudioSessionManager: BaseAudioSessionController {

    private var routeObserver: (any NSObjectProtocol)?
    private var interruptionObserver: (any NSObjectProtocol)?

    public override func activate() async {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playback,
                mode: .spokenAudio,
                // HFP is the modern name for the classic `.allowBluetooth`;
                // A2DP covers high-quality stereo Bluetooth output.
                options: [.allowBluetoothHFP, .allowBluetoothA2DP]
            )
            try session.setActive(true)
        } catch {
            // Quiet failure: local playback still works; only the
            // lock-screen continuity is degraded.
        }
        startObserving()
    }

    public override func deactivate() async {
        stopObserving()
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    // MARK: Observers

    private func startObserving() {
        let center = NotificationCenter.default
        if routeObserver == nil {
            routeObserver = center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self,
                      let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
                else { return }
                MainActor.assumeIsolated {
                    self.handleRouteChange(Self.routeEvent(from: reason))
                }
            }
        }
        if interruptionObserver == nil {
            interruptionObserver = center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.handleInterruption(Self.interruptionEvent(from: note))
                }
            }
        }
    }

    private func stopObserving() {
        let center = NotificationCenter.default
        if let routeObserver {
            center.removeObserver(routeObserver)
            self.routeObserver = nil
        }
        if let interruptionObserver {
            center.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
    }

    private static func routeEvent(from reason: AVAudioSession.RouteChangeReason) -> AudioRouteEvent {
        switch reason {
        case .oldDeviceUnavailable: return .oldDeviceUnavailable
        case .newDeviceAvailable: return .newDeviceAvailable
        case .categoryChange: return .categoryChange
        default: return .unknown
        }
    }

    private static func interruptionEvent(from note: Notification) -> AudioInterruptionEvent {
        guard let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return .unknown }
        switch type {
        case .began:
            return .began
        case .ended:
            let rawOptions = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            return .ended(shouldResume: options.contains(.shouldResume))
        default:
            return .unknown
        }
    }
}
#endif
