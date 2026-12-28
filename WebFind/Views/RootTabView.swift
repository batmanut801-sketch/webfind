import SwiftUI

struct RootTabView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            SearchView()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            CrawlView()
                .tabItem { Label("Crawl", systemImage: "arrow.down.circle") }
            SeedsView()
                .tabItem { Label("Seeds", systemImage: "list.bullet") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .background:
                BackgroundRefresh.scheduleNext()
            case .active:
                model.refreshIndexCount()
            default:
                break
            }
        }
        .tint(.indigo)
    }
}
