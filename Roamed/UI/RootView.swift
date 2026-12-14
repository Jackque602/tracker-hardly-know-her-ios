import SwiftUI

@MainActor
struct RootView: View {

    @EnvironmentObject private var container: AppContainer

    var body: some View {
        TabView {
            MapScreen(container: container)
                .tabItem { Label("Map", systemImage: "map") }

            DaysScreen(container: container)
                .tabItem { Label("Days", systemImage: "play.circle") }

            PlacesScreen(container: container)
                .tabItem { Label("Places", systemImage: "mappin.and.ellipse") }

            StatsScreen(container: container)
                .tabItem { Label("Stats", systemImage: "chart.bar") }

            SettingsScreen(container: container)
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
    }
}
