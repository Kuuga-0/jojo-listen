import SwiftUI
import JoJoIOSCore

#if os(iOS)
/// The iOS Companion app entry point — pure SwiftUI + AVFoundation +
/// MediaPlayer + UIKit haptics, zero WebView / Tauri (ADR-0004).
///
/// Dark night-glass appearance and the background-audio entitlement are
/// pinned in `Resources/Info.plist` (`UIUserInterfaceStyle = Dark`,
/// `UIBackgroundModes = ["audio"]`, Bonjour `_jojo-sync._tcp` for LAN
/// discovery). The dependency bundle is built once here and injected
/// down through `CompanionRootView` — T5 swaps the in-memory core for
/// the live UniFFI client in one line:
///
///     CompanionContainer.makeLive(coreClient: LiveJoJoCoreClient(...))
@main
struct JoJoIOSApp: App {

    @State private var container = CompanionContainer.makeLive()

    var body: some Scene {
        WindowGroup {
            CompanionRootView(container: container)
        }
    }
}
#else
/// macOS host builds of this package run the unit test suite only —
/// the app entry itself is iOS-only.
public enum JoJoIOSAppHostStub {}
#endif
