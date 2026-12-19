import Foundation

/// Deterministic, dependency-free word segmentation for subtitle lines.
///
/// Mirrors the web `segmenter.ts` fallback rules: contractions
/// ("don't", "we're"), hyphen chains ("state-of-the-art"), decimals
/// ("3.14"), and per-scalar punctuation tokens. Space-less scripts
/// (Han / Hiragana / Katakana / Thai) are split per character so each
/// glyph is individually tappable; everything else forms space-delimited
/// word runs.
///
/// Offsets are UTF-16 code-unit offsets into the segmented text.
public enum WordSegmenter {

    public static func segment(_ text: String) -> [WordToken] {
        guard !text.isEmpty else { return [] }

        var tokens: [WordToken] = []
        var current = String.UnicodeScalarView()
        var runStart = 0
        var offset = 0

        var iter = text.unicodeScalars.makeIterator()
        var lookahead = iter.next()

        func flushWord() {
            guard !current.isEmpty else { return }
            tokens.append(WordToken(
                text: String(current),
                isWord: true,
                startOffset: runStart,
                endOffset: offset
            ))
            current = String.UnicodeScalarView()
        }

        func appendPunctuation(_ scalar: Unicode.Scalar) {
            let start = offset
            offset += utf16Width(scalar)
            runStart = offset
            tokens.append(WordToken(
                text: String(String.UnicodeScalarView([scalar])),
                isWord: false,
                startOffset: start,
                endOffset: offset
            ))
        }

        while let scalar = lookahead {
            lookahead = iter.next()
            let width = utf16Width(scalar)

            // Whitespace ends any run.
            if scalar.properties.isWhitespace {
                flushWord()
                offset += width
                runStart = offset
                continue
            }

            // Space-less scripts: every glyph is its own tappable token.
            if isPerCharacterScript(scalar) {
                flushWord()
                let start = offset
                offset += width
                runStart = offset
                tokens.append(WordToken(
                    text: String(String.UnicodeScalarView([scalar])),
                    isWord: true,
                    startOffset: start,
                    endOffset: offset
                ))
                continue
            }

            // Plain word scalars accumulate into the current run.
            if isWordScalar(scalar) {
                if current.isEmpty { runStart = offset }
                current.append(scalar)
                offset += width
                continue
            }

            // Apostrophe: part of the word only when a letter follows
            // ("don't" stays one token; a dangling "'" is punctuation).
            if scalar == "'" || scalar == "’" {
                if let next = lookahead, isWordScalar(next) {
                    if current.isEmpty { runStart = offset }
                    current.append(scalar)
                    offset += width
                    continue
                }
                flushWord()
                appendPunctuation(scalar)
                continue
            }

            // Hyphen: chain words greedily when a word scalar follows.
            if scalar == "-" || scalar == "‐" || scalar == "–" {
                if let next = lookahead, isWordScalar(next) {
                    if current.isEmpty { runStart = offset }
                    current.append(scalar)
                    offset += width
                    continue
                }
                flushWord()
                appendPunctuation(scalar)
                continue
            }

            // Decimal point: merge only digits.digits ("3.14").
            if scalar == "." {
                let isDigitRun = !current.isEmpty
                    && current.allSatisfy { $0.properties.numericType != nil }
                if isDigitRun, let next = lookahead, next.properties.numericType != nil {
                    current.append(scalar)
                    offset += width
                    continue
                }
                flushWord()
                appendPunctuation(scalar)
                continue
            }

            // Any other non-word scalar is punctuation.
            flushWord()
            appendPunctuation(scalar)
        }

        flushWord()
        return tokens
    }

    // MARK: - Scalar classification

    private static func utf16Width(_ scalar: Unicode.Scalar) -> Int {
        scalar.value > 0xFFFF ? 2 : 1
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        if isASCIIWordScalar(scalar) || ("0"..."9").contains(scalar) { return true }
        // Letters of scripts that use spaces (Latin beyond ASCII, Hangul,
        // Cyrillic, Greek, Arabic, Hebrew, …) and numbers. CJK/kana/Thai are
        // handled per-character above before reaching this predicate.
        return (scalar.properties.isAlphabetic || scalar.properties.numericType != nil)
            && !isPerCharacterScript(scalar)
    }

    private static func isASCIIWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    /// Han, Hiragana, Katakana, and Thai have no spaces between words;
    /// each character is treated as one tappable token.
    private static func isPerCharacterScript(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)   // CJK Unified Ideographs
            || (0x3400...0x4DBF).contains(v)   // CJK Extension A
            || (0x3040...0x30FF).contains(v)   // Hiragana + Katakana
            || (0x0E00...0x0E7F).contains(v)   // Thai
    }
}
