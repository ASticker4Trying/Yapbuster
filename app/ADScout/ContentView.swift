import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection = 0

    var body: some View {
        TabView(selection: $selection) {
            HomeView(goSearch: { query in
                store.pendingSearch = query
                selection = 1
            }, goLibrary: {
                selection = 4
            })
            .tabItem { Label("Home", systemImage: "house") }
            .tag(0)
            .badge(store.hits.count)

            SearchView()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(1)

            WatchlistView()
                .tabItem { Label("Watchlist", systemImage: "eye") }
                .tag(2)

            WatchedView()
                .tabItem { Label("Watched", systemImage: "checkmark.circle") }
                .tag(3)

            // The vault Downloads screen became the
            // Library tab (2.2.1); Settings moved behind
            // gear buttons on Home and Library — five tabs
            // is the iPhone's comfortable limit, and a
            // sixth would have collapsed into a More tab.
            NavigationStack {
                VaultDownloadsView()
            }
            .tabItem { Label("Library", systemImage: "arrow.down.circle") }
            .tag(4)
        }
        // The tab bar sits on Surface, not system gray
        // (2.7); the selected tab is gold via the app tint.
        .toolbarBackground(Theme.surface, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        // One player for the whole app (2.5): a single
        // sheet at the root instead of a push registered
        // inside every tab's stack — the pattern that
        // crashed 2.2 — plus a mini-player bar above the
        // tabs whenever something is loaded.
        .sheet(isPresented: $player.showPlayer) {
            NavigationStack {
                VaultNowPlayingView()
            }
        }
        // The mini player floats as an overlay above
        // the tab bar (2.7.1), not in the bottom
        // safe-area inset: the inset bar could swallow
        // the tab bar's touches, leaving the tabs dead
        // whenever something was loaded. An overlay only
        // takes touches inside its own frame, and the
        // bottom padding holds that frame clear of the
        // tab strip.
        .overlay(alignment: .bottom) {
            if player.current != nil && !player.showPlayer {
                MiniPlayerBar()
                    .padding(.bottom, 49)
            }
        }
        .task {
            player.attach(store: store)
            // Restore last session's queue, paused (2.5).
            player.restoreFromStore()
            if store.didRecoverFromBackup {
                Announce.post("Your lists were recovered from the automatic backup.")
            }
            // Launch check: refresh the watchlist once per
            // opening so Home's "New for you" is current.
            guard !store.didLaunchCheck else { return }
            store.didLaunchCheck = true
            if store.backgroundChecks {
                // Asking is idempotent, and the 1.6
                // default can turn checks on without a
                // visit to Settings, where the ask used to
                // live.
                BackgroundCheck.requestNotificationPermission()
                BackgroundCheck.schedule()
            }
            // One-time seed titles (1.6), resolved before
            // the check so a seeded title gets its silent
            // baseline from the same pass.
            await store.seedWatchlistIfNeeded()
            let fresh = await store.checkWatchlist()
            if !fresh.isEmpty {
                Announce.post("\(fresh.count) new \(fresh.count == 1 ? "hit" : "hits"). See New for you on Home.")
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Saves are coalesced on a timer (1.9); land
            // any pending write before the process can be
            // suspended.
            if phase == .background {
                store.flushPendingSave()
            }
        }
    }
}


/// The mini-player (2.5): episode + show, play/pause,
/// and a tap through to the full player — visible on
/// every tab while something is loaded.
private struct MiniPlayerBar: View {
    @EnvironmentObject private var player: VaultPlayer

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    player.showPlayer = true
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(player.current?.episodeName ?? "")
                            .font(.subheadline)
                            .bold()
                            .lineLimit(1)
                        Text(player.current?.showTitle ?? "")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .lineLimit(1)
                    }
                }
                .accessibilityLabel("Now playing: \(player.current?.episodeName ?? ""), from \(player.current?.showTitle ?? ""). Open the player.")
                Spacer()
                Button {
                    player.toggle()
                } label: {
                    Label(player.isPlaying ? "Pause" : "Play",
                          systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            // A hairline of progress along the bar's
            // bottom edge (2.7) — decoration; the player
            // screen speaks the position in words.
            if player.duration > 0 {
                GoldProgressBar(fraction: player.position / player.duration)
            }
        }
        .background(Theme.surface)
        .accessibilityAction(.magicTap) {
            player.toggle()
        }
    }
}
