import Foundation

/// A lenient SRT parser — enough to build real subtitle tracks in the
/// in-memory core and in tests. Blocks are separated by blank lines; a
/// block needs a `00:00:01,000 --> 00:00:04,000` timeline line, and any
/// leading all-digit line becomes the cue's stable `id` (mirroring the web
/// parser's SRT-sequence ids). HTML-style tags are stripped from `text`
/// and preserved in `originalText`.
public enum SrtParser {

    public static func parse(_ content: String) throws -> [SubtitleCue] {
        let lines = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var cues: [SubtitleCue] = []
        var index = 0
        var block: [String] = []

        func flushBlock() throws {
            guard !block.isEmpty else { return }
            defer { block = [] }
            guard let timelineLineIndex = block.firstIndex(where: { $0.contains("-->") }) else {
                // Not a cue block (e.g. a stray header); skip it.
                return
            }
            guard let (start, end) = parseTimeline(block[timelineLineIndex]) else {
                throw JoJoError.invalidSubtitle("Unreadable timeline: \(block[timelineLineIndex])")
            }
            guard start < end else {
                throw JoJoError.invalidSubtitle("Cue ends before it starts: \(block[timelineLineIndex])")
            }

            // Leading all-digit lines are the SRT sequence id.
            var id = "\(index + 1)"
            if timelineLineIndex > 0, block[0].trimmingCharacters(in: .whitespaces).allSatisfy(\.isNumber) {
                id = block[0].trimmingCharacters(in: .whitespaces)
            }

            let textLines = Array(block[(timelineLineIndex + 1)...])
            let raw = textLines.joined(separator: "\n")
            let cleaned = stripTags(raw)
            guard !cleaned.isEmpty else { return }

            cues.append(SubtitleCue(
                id: id,
                index: index,
                startTime: start,
                endTime: end,
                text: cleaned,
                originalText: raw
            ))
            index += 1
        }

        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                try flushBlock()
            } else {
                block.append(line)
            }
        }
        try flushBlock()

        return cues
    }

    // MARK: - Timestamps

    /// Parses `00:00:01,000 --> 00:00:04,000` (millisecond separator `,`
    /// or `.` both tolerated; hours optional).
    public static func parseTimeline(_ line: String) -> (start: Double, end: Double)? {
        let parts = line
            .replacingOccurrences(of: "-->", with: "→")
            .split(separator: "→")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let start = parseTimestamp(parts[0]),
              let end = parseTimestamp(parts[1])
        else { return nil }
        return (start, end)
    }

    /// Parses `hh:mm:ss,mmm` — with `mm:ss,mmm` and bare `ss,mmm` tolerated.
    public static func parseTimestamp(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if let comma = text.firstIndex(of: ",") {
            text = text[..<comma] + "." + text[text.index(after: comma)...]
        }
        let components = text.split(separator: ":").map { Double($0) }
        guard !components.contains(where: { $0 == nil }) else { return nil }
        let values = components.compactMap { $0 }
        switch values.count {
        case 1:
            return values[0]
        case 2:
            return values[0] * 60 + values[1]
        case 3:
            return values[0] * 3600 + values[1] * 60 + values[2]
        default:
            return nil
        }
    }

    // MARK: - Cleaning

    /// Strips `<…>` HTML-style tags and collapses runs of whitespace.
    public static func stripTags(_ text: String) -> String {
        var out = ""
        var inTag = false
        for scalar in text.unicodeScalars {
            if scalar == "<" {
                inTag = true
            } else if scalar == ">" {
                inTag = false
            } else if !inTag {
                out.unicodeScalars.append(scalar)
            }
        }
        var collapsed = ""
        var lastWasWhitespace = false
        for scalar in out.unicodeScalars {
            if scalar.properties.isWhitespace {
                if !lastWasWhitespace { collapsed.unicodeScalars.append(" ") }
                lastWasWhitespace = true
            } else {
                collapsed.unicodeScalars.append(scalar)
                lastWasWhitespace = false
            }
        }
        return collapsed.trimmingCharacters(in: .whitespaces)
    }
}
