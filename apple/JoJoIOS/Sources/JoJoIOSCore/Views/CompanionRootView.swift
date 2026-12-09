import SwiftUI
import JoJoKit

/// The Companion root: a `NavigationStack` carrying the two-screen flow
/// (library → player), the shared quiet toast overlay, and the Settings
/// sheet — one identity, night-glass dark throughout.
///
/// The container (core client + secret store + audio session + Now
/// Playing + haptics) is injectable for previews and tests; the default
/// `CompanionContainer.makeLive()` wires the production bundle.
public struct CompanionRootView: View {

    @State private var coordinator: CompanionCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(container: CompanionContainer? = nil) {
        let resolved = container ?? CompanionContainer.makeLive()
        _coordinator = State(initialValue: CompanionCoordinator(container: resolved))
    }

    public var body: some View {
        @Bindable var coordinator = coordinator
        return NavigationStack(
            path: Binding(
                get: { coordinator.path },
                set: { coordinator.setPath($0) }
            )
        ) {
            CompanionLibraryView(coordinator: coordinator)
                .navigationDestination(for: CompanionCoordinator.Screen.self) { screen in
                    destination(for: screen)
                }
        }
        .overlay {
            ToastOverlayView(messages: coordinator.toasts) { id in
                coordinator.dismissToast(id: id)
            }
        }
        .task {
            // One-time scene bootstrap: the persisted JoJo Remote
            // auto-connect preference (scan immediately when enabled).
            await coordinator.bootstrapRemote()
        }
        .sheet(
            isPresented: Binding(
                get: { coordinator.isSettingsPresented },
                set: { coordinator.setSettingsPresented($0) }
            )
        ) {
            CompanionSettingsSheet(coordinator: coordinator)
        }
        .onChange(of: coordinator.path) { _, newPath in
            // The system back / swipe pop bypasses dismissPlayer — tear the
            // session down whenever the player leaves the path.
            coordinator.syncPlayerSession(with: newPath)
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func destination(for screen: CompanionCoordinator.Screen) -> some View {
        switch screen {
        case .library:
            CompanionLibraryView(coordinator: coordinator)
        case .player:
            if let session = coordinator.playerSession {
                CompanionPlayerView(coordinator: coordinator, session: session)
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
