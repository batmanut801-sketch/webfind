import SwiftUI

@main
struct WebFindApp: App {
    @StateObject private var model = AppModel.shared

    init() {
        BackgroundRefresh.register(model: AppModel.shared)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(model)
        }
    }
}
