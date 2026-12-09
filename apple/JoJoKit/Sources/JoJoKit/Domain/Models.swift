import Foundation

// MARK: - StudyStep

/// One of the five canonical 100LS stages
/// (1 blind-watch → 2 native-subtitle watch → 3 target-subtitle + lookup →
/// 4 line-by-line shadowing → 5 subtitle-off ×100).
///
/// A Clip carries a single current Step that the learner advances **by
/// hand**; the app only uses it as an advisory default (e.g. Step 2 defaults
/// the subtitle mode to Native) and never gates or locks any tool
/// (`CONTEXT.md`).
public enum StudyStep: Int, CaseIterable, Codable, Sendable, Hashable {
    case blindWatch = 1
    case nativeSubtitles = 2
    case lookup = 3
    case shadowing = 4
    case byEar = 5

    /// Advisory default subtitle mode per Step (task contract).
    public var advisorySubtitleMode: SubtitleMode {
        switch self {
        case .blindWatch: return .off
        case .nativeSubtitles: return .native
        case .lookup: return .target
        case .shadowing: return .target
        case .byEar: return .off
        }
    }

    /// Short label shown beside the number ("1 Blind", …, "5 ×100").
    public var shortLabel: String {
        switch self {
        case .blindWatch: return "Blind"
        case .nativeSubtitles: return "Native"
        case .lookup: return "Lookup"
        case .shadowing: return "Shadow"
        case .byEar: return "×100"
        }
    }

    /// Clamps any integer into the canonical 1…5 range.
    public init(clamping raw: Int) {
        self = StudyStep(rawValue: min(5, max(1, raw))) ?? .blindWatch
    }
}

// MARK: - SubtitleMode

/// Which subtitle track is shown: Off (blind), Native (learner's language),
/// Target (language being learned), or Dual (both). (`CONTEXT.md`.)
public enum SubtitleMode: String, CaseIterable, Codable, Sendable {
    case off
    case native
    case target
    case dual

    public func cycle() -> SubtitleMode {
        switch self {
        case .off: return .native
        case .native: return .target
        case .target: return .dual
        case .dual: return .off
        }
    }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .native: return "Native"
        case .target: return "Target"
        case .dual: return "Dual"
        }
    }
}

// MARK: - SubtitleRole

/// The role a subtitle track plays for a Clip: `target` is the language being
/// learned (the word-segmented, clickable track); `native` is the learner's
/// own language for Step-2 plot comprehension. Per ADR-0002 a Clip may carry
/// up to two real tracks, and the Native view is LLM-generated per line when
/// only a Target track exists.
public enum SubtitleRole: String, Codable, Sendable, CaseIterable {
    case target
    case native
}

// MARK: - SubtitleCue

/// A single timed subtitle line.
public struct SubtitleCue: Identifiable, Equatable, Hashable, Codable, Sendable {
    /// Unique identifier (the SRT sequence number or ASS ID).
    public let id: String
    /// 0-based position of this cue within its track.
    public let index: Int
    /// Start time in seconds.
    public let startTime: Double
    /// End time in seconds.
    public let endTime: Double
    /// Cleaned text (formatting tags stripped).
    public let text: String
    /// Original text with formatting tags preserved.
    public let originalText: String

    public init(
        id: String,
        index: Int,
        startTime: Double,
        endTime: Double,
        text: String,
        originalText: String? = nil
    ) {
        self.id = id
        self.index = index
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.originalText = originalText ?? text
    }

    public var duration: Double { endTime - startTime }

    public func contains(time: Double) -> Bool {
        time >= startTime && time <= endTime
    }

    /// Evenly distributes word timing across the cue, mirroring the React
    /// `SubtitleRenderer` (words share the cue duration; punctuation inherits
    /// the boundary of the preceding word).
    public func wordTiming(for tokens: [WordToken]) -> [(token: WordToken, start: Double, end: Double)] {
        let wordCount = tokens.filter(\.isWord).count
        guard wordCount > 0 else {
            return tokens.map { ($0, startTime, endTime) }
        }
        let perWord = max(0, duration) / Double(wordCount)
        var result: [(WordToken, Double, Double)] = []
        result.reserveCapacity(tokens.count)
        var wordsPlaced = 0
        for token in tokens {
            if token.isWord {
                let start = startTime + perWord * Double(wordsPlaced)
                result.append((token, start, start + perWord))
                wordsPlaced += 1
            } else {
                let boundary = wordsPlaced > 0
                    ? startTime + perWord * Double(wordsPlaced)
                    : startTime
                result.append((token, boundary, boundary))
            }
        }
        return result
    }

    /// Index (into `tokens`) of the word currently being spoken at `time`,
    /// or nil when the playhead is between words / the cue has no words.
    public func activeWordIndex(for tokens: [WordToken], at time: Double) -> Int? {
        for (offset, entry) in wordTiming(for: tokens).enumerated() where entry.token.isWord {
            if time >= entry.start && time < entry.end {
                return offset
            }
        }
        return nil
    }
}

public extension Array where Element == SubtitleCue {
    /// Index of the cue active at `time`, or nil between lines.
    func index(at time: Double) -> Int? {
        firstIndex { $0.contains(time: time) }
    }

    /// The first cue that starts strictly after `time`.
    func firstCue(after time: Double) -> SubtitleCue? {
        first { $0.startTime > time + 0.01 }
    }
}

// MARK: - WordToken

/// One segment of a segmented subtitle line. Offsets are UTF-16 code-unit
/// offsets into the cue text (mirroring the web segmenter contract).
public struct WordToken: Identifiable, Equatable, Hashable, Codable, Sendable {
    /// The segment's surface text.
    public let text: String
    /// True when the segment is a real word (clickable for LLM analysis).
    public let isWord: Bool
    public let startOffset: Int
    public let endOffset: Int

    public init(text: String, isWord: Bool, startOffset: Int, endOffset: Int) {
        self.text = text
        self.isWord = isWord
        self.startOffset = startOffset
        self.endOffset = endOffset
    }

    public var id: String { "\(startOffset)-\(endOffset)-\(text)" }
}

// MARK: - SubtitleTrack

/// A subtitle track attached to a Clip. The Native track may be
/// `isGenerated` (LLM-produced) when only a Target file was imported
/// (ADR-0002). A nil role means legacy/untagged, treated as target.
public struct SubtitleTrack: Identifiable, Equatable, Codable, Sendable {
    public let id: Int
    public let videoId: Int
    public let format: String
    public let language: String?
    public let role: SubtitleRole?
    public let isGenerated: Bool
    public let cues: [SubtitleCue]

    public init(
        id: Int,
        videoId: Int,
        format: String,
        language: String?,
        role: SubtitleRole?,
        isGenerated: Bool,
        cues: [SubtitleCue]
    ) {
        self.id = id
        self.videoId = videoId
        self.format = format
        self.language = language
        self.role = role
        self.isGenerated = isGenerated
        self.cues = cues
    }

    public var effectiveRole: SubtitleRole { role ?? .target }
}

// MARK: - LineProgress

/// Per-line state for Step-4 drilling and the Needs-work (待加强) list.
public struct LineProgress: Identifiable, Equatable, Codable, Sendable {
    /// 0-based cue index within the Target track.
    public let cueIndex: Int
    /// How many times this single line has been looped (no fixed target).
    public let drillCount: Int
    /// Learner-set mark flagging the line for extra drilling / review.
    public let needsWork: Bool

    public init(cueIndex: Int, drillCount: Int, needsWork: Bool) {
        self.cueIndex = cueIndex
        self.drillCount = drillCount
        self.needsWork = needsWork
    }

    public var id: Int { cueIndex }
}

// MARK: - AbLoop

/// A saved manual A–B loop for a Clip.
public struct AbLoop: Identifiable, Equatable, Codable, Sendable {
    public let id: Int
    public let videoId: Int
    public let startTime: Double
    public let endTime: Double
    public let label: String?

    public init(id: Int, videoId: Int, startTime: Double, endTime: Double, label: String?) {
        self.id = id
        self.videoId = videoId
        self.startTime = startTime
        self.endTime = endTime
        self.label = label
    }
}

// MARK: - ClipSummary

/// The library row / read-model for a Clip (the Rust core's `VideoInfo`).
public struct ClipSummary: Identifiable, Equatable, Codable, Sendable {
    public let id: Int
    public let filePath: String
    public let fileName: String
    public let duration: Double?
    public let lastPosition: Double?
    /// 100LS current Step (1…5), advisory.
    public let currentStep: StudyStep
    /// Step-5 whole-clip shadowing Passes accrued so far.
    public let passCount: Int
    /// The Pass goal — the "100" in 100LS.
    public let passTarget: Int
    /// Cross-device Clip identity (sync matches Clips by content hash).
    public let contentHash: String
    public let hasTargetSubtitle: Bool
    public let hasNativeSubtitle: Bool
    /// Count of lines marked Needs-work for this Clip.
    public let needsWorkCount: Int

    public init(
        id: Int,
        filePath: String,
        fileName: String,
        duration: Double?,
        lastPosition: Double?,
        currentStep: StudyStep,
        passCount: Int,
        passTarget: Int,
        contentHash: String,
        hasTargetSubtitle: Bool,
        hasNativeSubtitle: Bool,
        needsWorkCount: Int
    ) {
        self.id = id
        self.filePath = filePath
        self.fileName = fileName
        self.duration = duration
        self.lastPosition = lastPosition
        self.currentStep = currentStep
        self.passCount = passCount
        self.passTarget = passTarget
        self.contentHash = contentHash
        self.hasTargetSubtitle = hasTargetSubtitle
        self.hasNativeSubtitle = hasNativeSubtitle
        self.needsWorkCount = needsWorkCount
    }

    /// Progress fraction 0…1 for the library ledger's quiet mono meta.
    public var progressFraction: Double {
        guard let duration, duration > 0, let lastPosition else { return 0 }
        return min(1, max(0, lastPosition / duration))
    }
}

// MARK: - LLM

/// The LLM endpoint configuration. `apiKey` is sourced from the OS Keychain
/// (`KeychainStore`) and must never be persisted anywhere else.
public struct LlmConfig: Equatable, Codable, Sendable {
    public let apiBaseUrl: String
    public let model: String
    public let apiKey: String
    public let nativeLanguage: String
    public let targetLanguage: String

    public init(
        apiBaseUrl: String,
        model: String,
        apiKey: String,
        nativeLanguage: String,
        targetLanguage: String
    ) {
        self.apiBaseUrl = apiBaseUrl
        self.model = model
        self.apiKey = apiKey
        self.nativeLanguage = nativeLanguage
        self.targetLanguage = targetLanguage
    }
}

public struct LlmUsageContext: Equatable, Codable, Sendable, Identifiable {
    public let example: String
    public let explanation: String

    public init(example: String, explanation: String) {
        self.example = example
        self.explanation = explanation
    }

    public var id: String { example }
}

public struct LlmGrammarNote: Equatable, Codable, Sendable, Identifiable {
    public let point: String
    public let explanation: String

    public init(point: String, explanation: String) {
        self.point = point
        self.explanation = explanation
    }

    public var id: String { point }
}

public struct LlmVocabularyItem: Equatable, Codable, Sendable, Identifiable {
    public let word: String
    public let definition: String
    /// Pronunciation hint, e.g. "/fɪn/". Rendered in mono.
    public let pronunciation: String

    public init(word: String, definition: String, pronunciation: String) {
        self.word = word
        self.definition = definition
        self.pronunciation = pronunciation
    }

    public var id: String { word }
}

/// The analysis payload for one tapped subtitle line.
public struct LlmResponse: Equatable, Codable, Sendable {
    public let translation: String
    public let usageContext: [LlmUsageContext]
    public let grammarNotes: [LlmGrammarNote]
    public let vocabulary: [LlmVocabularyItem]

    public init(
        translation: String,
        usageContext: [LlmUsageContext],
        grammarNotes: [LlmGrammarNote],
        vocabulary: [LlmVocabularyItem]
    ) {
        self.translation = translation
        self.usageContext = usageContext
        self.grammarNotes = grammarNotes
        self.vocabulary = vocabulary
    }
}

// MARK: - Progress & Sync

/// Persisted playback position for a Clip.
public struct WatchProgress: Equatable, Codable, Sendable {
    public let videoId: Int
    public let positionSeconds: Double
    public let playbackRate: Double

    public init(videoId: Int, positionSeconds: Double, playbackRate: Double) {
        self.videoId = videoId
        self.positionSeconds = positionSeconds
        self.playbackRate = playbackRate
    }
}

/// What one LAN sync round reconciled (ADR-0003: local-first, peer-to-peer,
/// field-level Merge + whole-Clip Mirror).
public struct SyncRoundOutcome: Equatable, Codable, Sendable {
    public let peersFound: Int
    public let clipsMerged: Int
    public let clipsSent: Int
    public let clipsReceived: Int
    public let summary: String
    public let hadError: Bool

    public init(
        peersFound: Int,
        clipsMerged: Int,
        clipsSent: Int,
        clipsReceived: Int,
        summary: String,
        hadError: Bool
    ) {
        self.peersFound = peersFound
        self.clipsMerged = clipsMerged
        self.clipsSent = clipsSent
        self.clipsReceived = clipsReceived
        self.summary = summary
        self.hadError = hadError
    }

    /// The quiet default outcome when no peers were awake on the network.
    public static let noPeers = SyncRoundOutcome(
        peersFound: 0,
        clipsMerged: 0,
        clipsSent: 0,
        clipsReceived: 0,
        summary: "No peers found on this network.",
        hadError: false
    )
}

// MARK: - Errors

public enum JoJoError: Error, Equatable, Sendable {
    case clipNotFound(Int)
    case cueNotFound(videoId: Int, cueIndex: Int)
    case unsupportedSubtitleFormat(String)
    case invalidSubtitle(String)
    case missingSubtitleTrack(videoId: Int, role: SubtitleRole)
}
