import Foundation
import Testing
import JoJoKit
@testable import JoJoMacCore

/// The native file-import seam: `NSOpenPanel` (faked) → core import, the
/// adjacent-subtitle auto-detect rule, and the manual attach path.
@Suite
@MainActor
struct ClipImporterTests {

    // MARK: - Fake panel

    final class FakeOpenPanel: OpenPanelSelecting {
        var allowedExtensions: [String] = []
        private let urls: [URL]
        private let confirmed: Bool
        private(set) var runCount = 0

        init(urls: [URL], confirmed: Bool = true) {
            self.urls = urls
            self.confirmed = confirmed
        }

        var selectedURLs: [URL] { urls }

        func runModalSelection() -> Bool {
            runCount += 1
            return confirmed
        }
    }

    private func makeTempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jojo-mac-tests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Adjacent subtitle discovery

    @Test
    func adjacentSubtitleFindsSameBasenameSubtitle() throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let media = dir.appendingPathComponent("lesson.mp4")
        try Data([0]).write(to: media)
        let srt = dir.appendingPathComponent("lesson.srt")
        try Data([0]).write(to: srt)

        #expect(ClipImporter.adjacentSubtitle(for: media) == srt)
    }

    @Test
    func adjacentSubtitlePrefersSrtThenAssThenVtt() throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let media = dir.appendingPathComponent("clip.mkv")
        try Data([0]).write(to: media)
        for ext in ["ass", "vtt"] {
            try Data([0]).write(to: dir.appendingPathComponent("clip.\(ext)"))
        }

        #expect(ClipImporter.adjacentSubtitle(for: media)?.pathExtension == "ass")

        try Data([0]).write(to: dir.appendingPathComponent("clip.srt"))
        #expect(ClipImporter.adjacentSubtitle(for: media)?.pathExtension == "srt")
    }

    @Test
    func adjacentSubtitleIgnoresDifferentBasenamesAndMissingFiles() throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let media = dir.appendingPathComponent("movie.mp4")
        try Data([0]).write(to: media)
        try Data([0]).write(to: dir.appendingPathComponent("other-movie.srt"))

        #expect(ClipImporter.adjacentSubtitle(for: media) == nil)
    }

    // MARK: - Import flow

    @Test
    func importAttachesAdjacentSubtitleAsTargetTrack() async throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let media = dir.appendingPathComponent("lesson.mp4")
        try Data([0]).write(to: media)
        let srtContent = """
        1
        00:00:01,000 --> 00:00:03,000
        Good morning.

        """
        try srtContent.write(
            to: dir.appendingPathComponent("lesson.srt"),
            atomically: true,
            encoding: .utf8
        )

        let core = InMemoryJoJoCoreClient()
        let panel = FakeOpenPanel(urls: [media])
        let importer = ClipImporter(core: core, panelFactory: { panel })

        let chosen = await importer.presentMediaSelection()
        #expect(chosen == media, "the media allowlist accepts mp4")
        #expect(panel.allowedExtensions == ClipImporter.mediaExtensions)

        let clip = try await core.importClip(filePath: media.path)
        let attached = await importer.attachAdjacentSubtitle(for: media, videoID: clip.id)
        #expect(attached == "lesson.srt", "the adjacent track auto-attaches")

        let tracks = try await core.getSubtitles(videoId: clip.id)
        #expect(tracks.count == 1)
        #expect(tracks.first?.effectiveRole == .target)
        #expect(tracks.first?.cues.first?.text.contains("Good morning") == true)
    }

    @Test
    func mediaSelectionRejectsDisallowedExtensions() async throws {
        let dir = makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let bogus = dir.appendingPathComponent("notes.txt")
        try Data([0]).write(to: bogus)

        let importer = ClipImporter(
            core: InMemoryJoJoCoreClient(),
            panelFactory: { FakeOpenPanel(urls: [bogus]) }
        )

        #expect(await importer.presentMediaSelection() == nil, "a .txt file is not importable")
    }

    @Test
    func cancelledPanelReturnsNothing() async {
        let importer = ClipImporter(
            core: InMemoryJoJoCoreClient(),
            panelFactory: { FakeOpenPanel(urls: [], confirmed: false) }
        )

        #expect(await importer.presentMediaSelection() == nil)
        #expect(await importer.presentSubtitleSelection() == nil)
    }

    @Test
    func mediaAllowlistMatchesTheTrayContract() {
        #expect(ClipImporter.mediaExtensions == ["mp4", "mov", "m4v", "mkv", "webm", "mp3", "m4a"])
        #expect(ClipImporter.subtitleExtensions == ["srt", "ass", "vtt"])
    }
}
