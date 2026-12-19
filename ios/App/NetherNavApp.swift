import SwiftUI

@main
struct NetherNavApp: App {
    @StateObject private var model = NavModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .onOpenURL { model.handle(url: $0) }
                .onChange(of: phase) { _, p in if p == .active { model.watch.wake() } }
        }
    }
}
