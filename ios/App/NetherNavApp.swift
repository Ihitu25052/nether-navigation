import SwiftUI

@main
struct NetherNavApp: App {
    @StateObject private var model = NavModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .onOpenURL { model.handle(url: $0) }
        }
    }
}
