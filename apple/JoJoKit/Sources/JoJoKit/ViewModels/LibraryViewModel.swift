import Foundation
import Observation

/// The Popover library surface: the quiet hairline ledger of Clips.
@MainActor
@Observable
public final class LibraryViewModel {

    public private(set) var clips: [ClipSummary] = []
    public private(set) var isLoading = false
    public private(set) var toast: ToastMessage?
    public private(set) var lastSyncOutcome: SyncRoundOutcome?

    private let core: any JoJoCoreClient

    public init(core: any JoJoCoreClient) {
        self.core = core
    }

    // MARK: - Clips

    public func loadClips() async {
        isLoading = true
        defer { isLoading = false }
        do {
            clips = try await core.listClips()
        } catch {
            toast = ToastMessage(kind: .error, message: "Couldn't load the library.")
        }
    }

    /// Imports a local media file into the library. Returns the new Clip,
    /// or nil (with a quiet error toast) when the core rejected it.
    @discardableResult
    public func importClip(filePath: String) async -> ClipSummary? {
        do {
            let clip = try await core.importClip(filePath: filePath)
            clips.insert(clip, at: 0)
            toast = ToastMessage(kind: .info, message: "Imported \(clip.fileName).")
            return clip
        } catch {
            toast = ToastMessage(kind: .error, message: "Import failed.")
            return nil
        }
    }

    // MARK: - LAN sync (ADR-0003)

    public func syncNow() async {
        do {
            let outcome = try await core.syncNow()
            lastSyncOutcome = outcome
            let kind: ToastMessage.Kind = outcome.hadError
                ? .error
                : (outcome.peersFound > 0 ? .success : .info)
            toast = ToastMessage(kind: kind, message: outcome.summary)
        } catch {
            toast = ToastMessage(kind: .error, message: "Sync failed.")
        }
    }

    public func dismissToast() {
        toast = nil
    }
}
