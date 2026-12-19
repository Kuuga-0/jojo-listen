import Foundation
@testable import JoJoIOSCore
import JoJoKit
import Testing

/// Pocket haptics: a normal cue earns a single light pulse; a Needs-work
/// cue earns the distinct double pulse (medium + 90 ms + heavy); a
/// disabled engine suppresses everything; duplicate crossings of the same
/// cue never double-fire. Verified at the policy level and through the
/// real session wiring with the recording engine.
@Suite
@MainActor
struct CompanionHapticsTests {

    // MARK: - Patterns

    @Test
    func normalCueEarnsASingleLightPulse() {
        var policy = HapticCuePolicy()
        let pattern = policy.decide(cueIndex: 0, needsWork: false, hapticsEnabled: true)
        #expect(pattern == .single)
        #expect(pattern?.pulses == [HapticPulse(style: .light, delay: 0)])
    }

    @Test
    func needsWorkCueEarnsTheDoublePulse() {
        var policy = HapticCuePolicy()
        let pattern = policy.decide(cueIndex: 0, needsWork: true, hapticsEnabled: true)
        #expect(pattern == .needsWorkAlert)
        #expect(pattern?.pulses == [
            HapticPulse(style: .medium, delay: 0),
            HapticPulse(style: .heavy, delay: HapticPattern.needsWorkGap),
        ])
        // The distinct double pulse: medium, then heavy 90 ms later.
        #expect(HapticPattern.needsWorkGap == 0.09)
    }

    @Test
    func disabledEngineSuppressesAllHaptics() {
        var policy = HapticCuePolicy()
        #expect(policy.decide(cueIndex: 0, needsWork: true, hapticsEnabled: false) == nil)
        #expect(policy.decide(cueIndex: 1, needsWork: false, hapticsEnabled: false) == nil)
        #expect(policy.decide(cueIndex: 2, needsWork: true, hapticsEnabled: false) == nil)
    }

    @Test
    func duplicateSameCueIndexDoesNotDoubleFire() {
        var policy = HapticCuePolicy()
        #expect(policy.decide(cueIndex: 3, needsWork: false, hapticsEnabled: true) != nil)
        #expect(policy.decide(cueIndex: 3, needsWork: false, hapticsEnabled: true) == nil)
        #expect(policy.decide(cueIndex: 3, needsWork: true, hapticsEnabled: true) == nil)
        // A genuinely new cue fires again.
        #expect(policy.decide(cueIndex: 4, needsWork: false, hapticsEnabled: true) != nil)
    }

    @Test
    func resetOpensAFreshClipCleanly() {
        var policy = HapticCuePolicy()
        _ = policy.decide(cueIndex: 0, needsWork: false, hapticsEnabled: true)
        policy.reset()
        // The new clip's cue 0 is a new line — it fires again.
        #expect(policy.decide(cueIndex: 0, needsWork: false, hapticsEnabled: true) != nil)
    }

    // MARK: - Session wiring (the real cue-cross callback path)

    @Test
    func sessionFiresHapticsAsThePlayheadCrossesCues() async throws {
        // Cue 1 is pre-marked Needs-work.
        let core = try await Fixtures.makeClientWithClip(needsWorkCue: 1)
        let haptics = RecordingHapticsEngine()
        let session = CompanionPlayerSession(
            container: Fixtures.makeTestContainer(core: core, haptics: haptics)
        )
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        defer { session.stop() }

        // Cues: (1…4), (5.5…7.25), (8…10).
        session.seek(to: 1.0) // Normal line — one light pulse.
        #expect(haptics.firedPulses == [HapticPulse(style: .light, delay: 0)])

        session.seek(to: 5.5) // Needs-work line — medium + 90 ms + heavy.
        #expect(haptics.firedPulses == [
            HapticPulse(style: .light, delay: 0),
            HapticPulse(style: .medium, delay: 0),
            HapticPulse(style: .heavy, delay: HapticPattern.needsWorkGap),
        ])

        // Re-seeking inside the same line never double-fires.
        session.seek(to: 6.0)
        #expect(haptics.firedPulses.count == 3)
    }

    @Test
    func sessionSuppressesHapticsWhenPreferenceIsDisabled() async throws {
        let core = try await Fixtures.makeClientWithClip(needsWorkCue: 1)
        let haptics = RecordingHapticsEngine()
        haptics.hapticsEnabled = false
        let session = CompanionPlayerSession(
            container: Fixtures.makeTestContainer(core: core, haptics: haptics)
        )
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        defer { session.stop() }

        session.seek(to: 1.0)
        session.seek(to: 5.5) // Needs-work line — suppressed.
        session.seek(to: 8.0)
        #expect(haptics.firedPulses.isEmpty)
    }

    @Test
    func sessionSeedsPreferenceFromTheSettingsStore() async throws {
        let core = try await Fixtures.makeClientWithClip()
        try await core.setSetting(key: CompanionHaptics.settingKey, value: "false")
        let haptics = RecordingHapticsEngine()
        #expect(haptics.hapticsEnabled)

        let session = CompanionPlayerSession(
            container: Fixtures.makeTestContainer(core: core, haptics: haptics)
        )
        let clip = try await Fixtures.firstClip(of: core)
        await session.start(clip: clip)
        defer { session.stop() }

        // The persisted "off" preference disabled the engine before any
        // cue crossing.
        #expect(!haptics.hapticsEnabled)
        session.seek(to: 1.0)
        #expect(haptics.firedPulses.isEmpty)
    }
}
