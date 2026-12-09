import Testing
@testable import JoJoKit

/// Word segmentation (mirroring the web `segmenter.ts` rules) and the SRT
/// parser that builds real tracks in the in-memory core.
@Suite
struct WordSegmentationTests {

    private func segment(_ text: String) -> [WordToken] {
        WordSegmenter.segment(text)
    }

    private func words(_ text: String) -> [String] {
        segment(text).filter(\.isWord).map(\.text)
    }

    // MARK: - Basics

    @Test
    func plainSentenceSplitsWordsAndPunctuation() {
        let tokens = segment("Hello, world!")
        #expect(tokens.map(\.text) == ["Hello", ",", "world", "!"])
        #expect(tokens.map(\.isWord) == [true, false, true, false])
    }

    @Test
    func offsetsAreUtf16Indices() {
        let tokens = segment("Hi there")
        #expect(tokens.count == 2)
        #expect(tokens[0].startOffset == 0)
        #expect(tokens[0].endOffset == 2)
        #expect(tokens[1].startOffset == 3)
        #expect(tokens[1].endOffset == 8)
    }

    // MARK: - Contractions

    @Test
    func contractionsStayOneToken() {
        #expect(words("don't") == ["don't"])
        #expect(words("I'm fine, we're OK and they've gone; she'll do; it's he'd") == [
            "I'm", "fine", "we're", "OK", "and", "they've", "gone", "she'll", "do", "it's", "he'd",
        ])
    }

    @Test
    func danglingApostropheIsPunctuation() {
        let tokens = segment("students' books")
        #expect(tokens.map(\.text) == ["students", "'", "books"])
    }

    // MARK: - Hyphens & decimals

    @Test
    func hyphenChainsMerge() {
        #expect(words("state-of-the-art") == ["state-of-the-art"])
        #expect(words("well-known") == ["well-known"])
        let tokens = segment("a - b")
        #expect(tokens.map(\.text) == ["a", "-", "b"], "a standalone hyphen is punctuation")
    }

    @Test
    func decimalsStayOneToken() {
        #expect(words("3.14") == ["3.14"])
        #expect(words("version 2.0 works") == ["version", "2.0", "works"])
        let tokens = segment("end.")
        #expect(tokens.map(\.text) == ["end", "."], "a trailing period splits off")
    }

    // MARK: - Space-less scripts

    @Test
    func cjkSplitsPerCharacter() {
        #expect(words("こんにちは") == ["こ", "ん", "に", "ち", "は"])
        #expect(words("世界") == ["世", "界"])
    }

    @Test
    func spaceDelimitedScriptsStayRuns() {
        #expect(words("안녕하세요 세계") == ["안녕하세요", "세계"])
    }

    // MARK: - Active word timing

    @Test
    func activeWordIndexFollowsEvenDistribution() {
        let cue = SubtitleCue(id: "1", index: 0, startTime: 10, endTime: 12, text: "one two three")
        let tokens = segment("one two three")   // 3 words over 2 s → ~0.67 s each
        #expect(cue.activeWordIndex(for: tokens, at: 10.1) == 0)
        #expect(cue.activeWordIndex(for: tokens, at: 10.8) == 1)
        #expect(cue.activeWordIndex(for: tokens, at: 11.6) == 2)
        #expect(cue.activeWordIndex(for: tokens, at: 9.9) == nil, "before the cue nothing is active")
    }

    // MARK: - SRT parsing

    @Test
    func srtParserParsesCuesStripsTagsAndKeepsOriginals() throws {
        let cues = try SrtParser.parse(Fixtures.sampleSrt)
        #expect(cues.count == 3)

        #expect(cues[0].id == "1")
        #expect(cues[0].index == 0)
        #expect(cues[0].startTime == 1.0)
        #expect(cues[0].endTime == 4.0)
        #expect(cues[0].text == "Hello world, it's a fine day.")
        #expect(cues[0].originalText == "Hello <i>world</i>, it's a fine day.")

        #expect(cues[1].startTime == 5.5)
        #expect(cues[1].endTime == 7.25)
        #expect(cues[1].text == "Second line.")
    }

    @Test
    func srtParserToleratesCrlfAndMissingIndices() throws {
        let content = "00:00:00,500 --> 00:00:02,000\r\nHi.\r\n\r\n9\r\n00:00:02,000 --> 00:00:03,000\r\nBye.\r\n"
        let cues = try SrtParser.parse(content)
        #expect(cues.count == 2)
        #expect(cues[0].startTime == 0.5)
        #expect(cues[1].id == "9")
    }

    @Test
    func srtParserRejectsReversedTimelines() {
        #expect(throws: JoJoError.self) {
            try SrtParser.parse("1\n00:00:05,000 --> 00:00:04,000\nBroken.\n")
        }
    }
}
