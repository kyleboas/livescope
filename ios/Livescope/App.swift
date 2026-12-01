import SwiftUI

@main struct LivescopeApp: App {
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .onAppear { Store.shared.start(); FrameClock.shared.start() }
                .onChange(of: phase) { _, p in
                    if p == .active { FrameClock.shared.start(); Store.shared.setActive(true) }
                    else if p == .background { FrameClock.shared.stop(); Store.shared.setActive(false) }
                }
        }
    }
}
