import SwiftUI

@main
struct ADScoutApp: App {
    @StateObject private var store = ScoutStore()
    @StateObject private var player = VaultPlayer()
    @StateObject private var downloads = VaultDownloadCenter()

    init() {
        BackgroundCheck.registerHandler()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(player)
                .environmentObject(downloads)
                // The video-store-at-night dressing (2.7):
                // the app lives in its dark theme, gold is
                // the tint (tab selection, controls), and
                // text rides in warm Paper white. All three
                // are appearance only — VoiceOver meets the
                // same tree either way.
                .preferredColorScheme(.dark)
                .tint(Theme.gold)
                .foregroundStyle(Theme.paper)
        }
    }
}
