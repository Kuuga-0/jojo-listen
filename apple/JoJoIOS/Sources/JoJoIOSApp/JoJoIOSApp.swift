import SwiftUI
import JoJoKit
import JoJoIOSCore

#if os(iOS)
/// The iOS Companion app entry point — pure SwiftUI + AVFoundation +
/// MediaPlayer + UIKit haptics, zero WebView / Tauri (ADR-0004).
///
/// Dark night-glass appearance and the background-audio entitlement are
/// pinned in `Resources/Info.plist` (`UIUserInterfaceStyle = Dark`,
/// `UIBackgroundModes = ["audio"]`, Bonjour `_jojo-sync._tcp` for LAN
/// discovery). The dependency bundle is built once here over the **live
/// Rust core** (`LiveJoJoCoreClient.openDefault()`, SQLite in the
/// sandbox's Application Support directory) and injected down through
/// `CompanionRootView`; previews and unit tests keep the in-memory core.
///
/// The LAN sync listener follows the scene: it runs while the app is
/// active and stops when it leaves the foreground (ADR-0003 — the
/// desktop anchors the sync; the Companion dials in while in hand).
@main
struct JoJoIOSApp: App {

    @State private var container: CompanionContainer
    @Environment(\.scenePhase) private var scenePhase

    init() {
        do {
            container = try CompanionContainer.openLive()
        } catch {
            // An unopenable study database is unrecoverable for this app —
            // fail loudly rather than silently studying against nothing.
            fatalError("JoJo Listen could not open its study database: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            CompanionRootView(container: container)
                .onChange(of: scenePhase) { _, phase in
                    guard !isPreview else { return }
                    switch phase {
                    case .active:
                        Task { try? await container.core.startSyncListener() }
                    case .background:
                        Task { try? await container.core.stopSyncListener() }
                    default:
                        break
                    }
                }
        }
    }

    /// SwiftUI previews run the app entry too — never touch the LAN or a
    /// second database from there.
    private var isPreview: Bool {
        ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
    }
}
#else
/// macOS host builds of this package run the unit test suite only —
/// the app entry itself is iOS-only.
public enum JoJoIOSAppHostStub {}
#endif
