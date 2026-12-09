import AppKit
import JoJoKit
import UniformTypeIdentifiers

// MARK: - OpenPanelSelecting

/// The `NSOpenPanel` seam — the unit tests fake it so the import flow is
/// fully drivable without a GUI.
@MainActor
public protocol OpenPanelSelecting: AnyObject {
    /// The file extensions the panel accepts (applied as a friendly
    /// filter where the OS supports it; selection is always validated in
    /// code afterwards).
    var allowedExtensions: [String] { get set }
    var selectedURLs: [URL] { get }
    /// Runs the panel modally. True when the user confirmed a selection.
    func runModalSelection() -> Bool
}

extension NSOpenPanel: OpenPanelSelecting {
    public var allowedExtensions: [String] {
        get { [] }
        set {
            // Broad system categories as the browser filter; the exact
            // extension allowlist is validated after selection so formats
            // without declared UTTypes (mkv, webm, m4a) stay selectable.
            allowedContentTypes = [UTType.audiovisualContent, UTType.audio]
        }
    }

    public var selectedURLs: [URL] { urls }

    public func runModalSelection() -> Bool {
        runModal() == .OK
    }
}

extension NSOpenPanel {
    /// An import panel preconfigured for JoJo media files.
    static func makeMediaPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.message = "Import a video or audio clip into JoJo Listen."
        panel.prompt = "Import"
        return panel
    }

    /// An attach panel preconfigured for subtitle files.
    static func makeSubtitlePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        panel.message = "Attach a subtitle file (.srt, .ass, .vtt)."
        panel.prompt = "Attach"
        return panel
    }
}

// MARK: - ClipImporter

/// Native macOS file import (`ADR-0004` shell ownership): `NSOpenPanel` →
/// `importClip`, with auto-attach of an adjacent `.srt`/`.ass`/`.vtt`
/// subtitle sitting next to the media file, or a manual attach panel.
@MainActor
public final class ClipImporter {

    /// The media formats JoJo imports (the legacy tray allowlist).
    public static let mediaExtensions = ["mp4", "mov", "m4v", "mkv", "webm", "mp3", "m4a"]
    /// The subtitle formats JoJo parses.
    public static let subtitleExtensions = ["srt", "ass", "vtt"]

    private let core: any JoJoCoreClient
    private let panelFactory: @MainActor () -> any OpenPanelSelecting

    public init(
        core: any JoJoCoreClient,
        panelFactory: @escaping @MainActor () -> any OpenPanelSelecting
    ) {
        self.core = core
        self.panelFactory = panelFactory
    }

    /// The production factory: a real `NSOpenPanel` per presentation.
    public static func defaultMediaPanelFactory() -> @MainActor () -> any OpenPanelSelecting {
        { NSOpenPanel.makeMediaPanel() }
    }

    public static func defaultSubtitlePanelFactory() -> @MainActor () -> any OpenPanelSelecting {
        { NSOpenPanel.makeSubtitlePanel() }
    }

    // MARK: - Media import

    /// Presents the Import Clip panel. Returns the chosen media URL, or
    /// nil when the user cancelled. The caller (the shell model) routes
    /// the import itself so the library ledger and its toast stay in the
    /// `LibraryViewModel`.
    public func presentMediaSelection() async -> URL? {
        let panel = panelFactory()
        panel.allowedExtensions = Self.mediaExtensions
        guard panel.runModalSelection() else { return nil }
        guard let url = panel.selectedURLs.first else { return nil }
        guard Self.mediaExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    // MARK: - Adjacent subtitle

    /// Imports the media file and auto-attaches an adjacent subtitle
    /// (same directory, same basename, `.srt`/`.ass`/`.vtt`). Returns the
    /// attached subtitle's file name, or nil when no adjacent file exists.
    @discardableResult
    public func attachAdjacentSubtitle(for media: URL, videoID: Int) async -> String? {
        guard let adjacent = Self.adjacentSubtitle(for: media) else { return nil }
        return await attach(subtitleURL: adjacent, videoID: videoID)
    }

    /// Presents the manual subtitle attach panel for a Clip.
    public func presentSubtitleSelection() async -> URL? {
        let panel = panelFactory()
        panel.allowedExtensions = Self.subtitleExtensions
        guard panel.runModalSelection() else { return nil }
        guard let url = panel.selectedURLs.first else { return nil }
        guard Self.subtitleExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    /// Attaches a subtitle file to a Clip as the Target track.
    @discardableResult
    public func attach(subtitleURL: URL, videoID: Int) async -> String? {
        let ext = subtitleURL.pathExtension.lowercased()
        guard Self.subtitleExtensions.contains(ext) else { return nil }
        guard let content = try? String(contentsOf: subtitleURL, encoding: .utf8) else { return nil }
        guard (try? await core.attachSubtitle(
            videoId: videoID,
            format: ext,
            language: nil,
            role: .target,
            content: content
        )) != nil else { return nil }
        return subtitleURL.lastPathComponent
    }

    /// Same-directory subtitle with a matching basename — the legacy
    /// auto-detect rule ("`movie.mp4` finds `movie.srt` next to it").
    public static func adjacentSubtitle(for media: URL) -> URL? {
        let base = media.deletingPathExtension().lastPathComponent
        let directory = media.deletingLastPathComponent()
        guard !base.isEmpty else { return nil }
        for ext in subtitleExtensions {
            let candidate = directory.appendingPathComponent("\(base).\(ext)")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
