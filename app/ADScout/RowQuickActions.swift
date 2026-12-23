import SwiftUI

/// Quick actions for title rows (1.6): "Add to watchlist"
/// and "Mark as watched" without opening the title page
/// first. Offered as VoiceOver custom actions on rows in
/// Search, Popular, Newly Described, and Home's hits —
/// and as ordinary swipe actions on the same rows. Both
/// routes call the same store methods the title page
/// uses, and announce the result the same way it does.
enum TitleRowQuickActions {

    /// The verdict row actions act on: the watchlist's
    /// stored verdict when there is one, else a stub built
    /// from what the row already knows — the same fallback
    /// the title page uses when the bridge is unreachable.
    static func actionVerdict(store: ScoutStore, ref: TitleRef) -> TitleVerdict {
        if let cached = store.cachedVerdict(tmdbId: ref.tmdbId, type: ref.type) {
            return cached
        }
        return TitleVerdict(
            tmdbId: ref.tmdbId, type: ref.type,
            title: ref.title, year: ref.year,
            seasons: store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type)?.totalSeasons
        )
    }

    static func isOnWatchlist(store: ScoutStore, ref: TitleRef) -> Bool {
        store.watchEntry(tmdbId: ref.tmdbId, type: ref.type) != nil
    }

    static func watchlistActionLabel(store: ScoutStore, ref: TitleRef) -> String {
        isOnWatchlist(store: store, ref: ref) ? "Remove from watchlist" : "Add to watchlist"
    }

    static func toggleWatchlist(store: ScoutStore, ref: TitleRef) {
        if isOnWatchlist(store: store, ref: ref) {
            store.removeFromWatchlist(tmdbId: ref.tmdbId, type: ref.type)
            Announce.post("Removed \(ref.title) from your watchlist.")
        } else {
            store.addToWatchlist(actionVerdict(store: store, ref: ref))
            Announce.post("Added \(ref.title) to your watchlist.")
        }
    }

    /// The watched action a row can honestly offer, or
    /// nil for none. Movies toggle the one watched mark,
    /// exactly like the title page. Shows have no single
    /// watched switch on the title page — their tracking
    /// is per season — so a show offers "Mark as watched"
    /// (every main season complete; specials are separate
    /// and never swept in) only when the season count is
    /// known, and "Mark as not watched" (all progress
    /// removed) once the show is fully watched.
    static func watchedActionLabel(store: ScoutStore, ref: TitleRef) -> String? {
        if ref.type == "movie" {
            let watched = store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type)?.watchedDate != nil
            return watched ? "Mark as not watched" : "Mark as watched"
        }
        if let entry = store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type),
           entry.isFullyWatched {
            return "Mark as not watched"
        }
        return knownSeasonCount(store: store, ref: ref) != nil ? "Mark as watched" : nil
    }

    private static func knownSeasonCount(store: ScoutStore, ref: TitleRef) -> Int? {
        if let seasons = store.cachedVerdict(tmdbId: ref.tmdbId, type: ref.type)?.seasons {
            return seasons
        }
        return store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type)?.totalSeasons
    }

    static func toggleWatched(store: ScoutStore, ref: TitleRef) {
        let verdict = actionVerdict(store: store, ref: ref)
        if ref.type == "movie" {
            let nowWatched = store.toggleWatchedMovie(verdict)
            Announce.post(nowWatched
                ? "\(ref.title) marked as watched."
                : "\(ref.title) marked as not watched.")
            return
        }
        if let entry = store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type),
           entry.isFullyWatched {
            store.removeWatched(tmdbId: ref.tmdbId, type: ref.type)
            Announce.post("\(ref.title) marked as not watched.")
            return
        }
        guard let total = verdict.seasons ?? knownSeasonCount(store: store, ref: ref),
              total > 0 else { return }
        // Main seasons only: specials (season 0) keep
        // their own tracking and don't count here.
        for season in 1...total {
            store.setSeasonComplete(verdict, season: season, complete: true)
        }
        Announce.post("\(ref.title) marked as watched.")
    }
}

extension View {
    /// VoiceOver custom actions for a title row: they
    /// appear in the actions rotor, alongside the row's
    /// default open action. Sighted UI is unchanged.
    func titleRowQuickActions(ref: TitleRef, store: ScoutStore) -> some View {
        self.accessibilityActions {
            Button(TitleRowQuickActions.watchlistActionLabel(store: store, ref: ref)) {
                TitleRowQuickActions.toggleWatchlist(store: store, ref: ref)
            }
            if let label = TitleRowQuickActions.watchedActionLabel(store: store, ref: ref) {
                Button(label) {
                    TitleRowQuickActions.toggleWatched(store: store, ref: ref)
                }
            }
        }
    }

    /// The same actions as standard swipe actions, for
    /// the rows that live in a List.
    func titleRowSwipeActions(ref: TitleRef, store: ScoutStore) -> some View {
        self.swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                TitleRowQuickActions.toggleWatchlist(store: store, ref: ref)
            } label: {
                Label(TitleRowQuickActions.watchlistActionLabel(store: store, ref: ref),
                      systemImage: TitleRowQuickActions.isOnWatchlist(store: store, ref: ref)
                        ? "eye.slash" : "eye")
            }
            if let label = TitleRowQuickActions.watchedActionLabel(store: store, ref: ref) {
                Button {
                    TitleRowQuickActions.toggleWatched(store: store, ref: ref)
                } label: {
                    Label(label, systemImage: "checkmark.circle")
                }
            }
        }
    }
}
