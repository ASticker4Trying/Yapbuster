import SwiftUI

/// One season's episode list, nested inside the title's
/// season tracker. Every episode is a watched toggle;
/// the header carries the season's progress plus the
/// whole-season actions.
struct SeasonDetailView: View {
    @EnvironmentObject private var store: ScoutStore
    let ref: TitleRef
    let season: Int

    @State private var seasonInfo: SeasonResponse?
    @State private var isLoading = true
    @State private var confirmClear = false

    /// VoiceOver focus anchors: the toggled episode row
    /// (F2), the progress line after a clear (F10), the
    /// first unwatched episode on arrival (C5).
    private enum FocusTarget: Hashable {
        case progress
        case episode(Int)
    }
    @AccessibilityFocusState private var focus: FocusTarget?

    /// Display name for this season: season 0 is the
    /// Specials everywhere it is named (1.6).
    private var seasonName: String {
        season == 0 ? "Specials" : "Season \(season)"
    }

    /// Mid-sentence form: "season 2" / "the specials".
    private var seasonPhrase: String {
        season == 0 ? "the specials" : "season \(season)"
    }

    private var entry: WatchedEntry? {
        store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type)
    }

    private var progress: SeasonProgress? {
        entry?.progress(for: season)
    }

    private var episodes: [SeasonEpisode] {
        seasonInfo?.sortedEpisodes ?? []
    }

    private var episodeCount: Int? {
        if let count = seasonInfo?.episodes.count { return count }
        return progress?.episodeCount
    }

    /// A season marked complete counts every episode as
    /// watched even before any single one is ticked.
    private func isWatched(_ episode: SeasonEpisode) -> Bool {
        (progress?.markedComplete ?? false)
            || (progress?.watchedEpisodes.contains(episode.episode) ?? false)
    }

    /// The first episode he hasn't watched yet — where
    /// focus lands when the season has progress, and the
    /// target of the jump button (C5).
    private var nextUnwatched: Int? {
        episodes.first { !isWatched($0) }?.episode
    }

    /// The verdict store actions act on; a stub built from
    /// what we already know, like the title screen's.
    private var actionVerdict: TitleVerdict {
        if let cached = store.cachedVerdict(tmdbId: ref.tmdbId, type: ref.type) {
            return cached
        }
        return TitleVerdict(tmdbId: ref.tmdbId, type: ref.type,
                            title: ref.title, year: ref.year,
                            seasons: entry?.totalSeasons)
    }

    var body: some View {
        List {
            Section {
                Text(progressText)
                    .accessibilityLabel(progressText)
                    .accessibilityFocused($focus, equals: .progress)
                Button("Mark whole season watched") {
                    store.setSeasonComplete(actionVerdict, season: season, complete: true)
                    Announce.post("\(seasonName) of \(ref.title) marked watched.")
                }
                .accessibilityLabel("Mark all of \(seasonPhrase) of \(ref.title) as watched")
                if let next = nextUnwatched {
                    Button("Jump to next unwatched episode") {
                        focus = .episode(next)
                    }
                    .accessibilityLabel("Jump to episode \(next), the next unwatched episode")
                }
                if let progress = progress, progress.hasProgress {
                    Button(season == 0 ? "Clear specials" : "Clear season", role: .destructive) {
                        confirmClear = true
                    }
                    .accessibilityLabel("Clear all watched progress for \(seasonPhrase)")
                }
            } header: {
                Text(seasonName)
            }

            Section("Episodes") {
                if isLoading && seasonInfo == nil {
                    HStack {
                        ProgressView()
                        Text("Loading episodes…")
                    }
                    .accessibilityLabel("Loading the episode list")
                } else if seasonInfo == nil {
                    Text("Couldn't load the episode list. The bridge may be unreachable.")
                        .foregroundStyle(.secondary)
                    Button("Try again") {
                        Task { await reload(announceLoad: true) }
                    }
                } else if episodes.isEmpty {
                    Text("No episodes listed for this season.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(episodes) { episode in
                        episodeRow(episode)
                    }
                }
            }
        }
        .yapScreen()
        .navigationTitle("\(ref.title) — \(seasonName)")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear \(seasonPhrase)?",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button(season == 0 ? "Clear specials" : "Clear season", role: .destructive) {
                store.clearSeason(actionVerdict, season: season)
                // The button that opened this dialog is
                // gone now; land focus on the progress line
                // and say what happened (F10).
                Announce.post("\(seasonName) progress cleared.")
                focus = .progress
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every watched mark for \(seasonPhrase) of \(ref.title).")
        }
        .task {
            // Register the opening like the title page
            // does (2.6): the list this page was pushed
            // from releases its VoiceOver focus anchor, so
            // focus can't be pulled back to the covered
            // screen.
            store.lastOpenedTitleID = ref.id
            let hadCache = store.cachedSeason(tmdbId: ref.tmdbId, season: season) != nil
            if let cached = store.cachedSeason(tmdbId: ref.tmdbId, season: season) {
                seasonInfo = cached
            }
            await reload(announceLoad: !hadCache)
            // ONE focus claim, after the episodes are in
            // and the push has settled (2.6). The old
            // land-early-then-land-again pair raced the
            // rebuild; combined with the covered list
            // still holding its own focus anchor, it
            // could strand VoiceOver on the covered
            // screen — the "hit Back to see the page" bug.
            try? await Task.sleep(nanoseconds: 250_000_000)
            if progress?.hasProgress == true {
                focusNextUnwatchedIfNeeded()
            } else {
                focus = .progress
            }
            Announce.screenChanged("\(ref.title), \(seasonName)")
        }
    }

    private func episodeRow(_ episode: SeasonEpisode) -> some View {
        let watched = isWatched(episode)
        return Button {
            store.toggleEpisode(actionVerdict, season: season,
                                episode: episode.episode, episodeCount: episodeCount)
            announceToggle(episode)
            focus = .episode(episode.episode)
        } label: {
            HStack {
                // Episode still (2.7): only when the bridge
                // sent one — no placeholder tiles in this
                // dense toggle list. Decoration only; the
                // row's spoken label is unchanged.
                if let still = episode.stillPath {
                    PosterImage(path: still, title: episode.name,
                                aspect: 16.0 / 9.0, width: 64,
                                placeholderText: .initials)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Episode \(episode.episode)")
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if !episode.name.isEmpty {
                        Text(episode.name)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let airDate = episode.airDate, !airDate.isEmpty {
                        Text("First aired \(displayDate(airDate))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if watched {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.watchedGreen)
                    Text("Watched")
                        .foregroundStyle(.primary)
                } else {
                    Text("Not watched")
                        .foregroundStyle(.primary)
                }
            }
        }
        .accessibilityLabel("Episode \(episode.episode)\(episode.name.isEmpty ? "" : ", \(episode.name)"), \(watched ? "watched" : "not watched")")
        .accessibilityHint(watched ? "Double tap to mark not watched" : "Double tap to mark watched")
        .accessibilityFocused($focus, equals: .episode(episode.episode))
    }

    /// Says what a toggle did, with the season's new
    /// running total (F2) — read back from the store,
    /// since the toggle may have expanded a whole-season
    /// mark into individual episodes.
    private func announceToggle(_ episode: SeasonEpisode) {
        let updated = store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type)?.progress(for: season)
        let nowWatched = (updated?.markedComplete ?? false)
            || (updated?.watchedEpisodes.contains(episode.episode) ?? false)
        var message = "Episode \(episode.episode) marked \(nowWatched ? "watched" : "not watched")."
        if let updated = updated {
            if let count = episodeCount {
                message += " \(updated.watchedCount) of \(count) episodes watched."
            } else if updated.watchedCount > 0 {
                message += " \(updated.watchedCount) \(updated.watchedCount == 1 ? "episode" : "episodes") watched."
            }
        }
        Announce.post(message)
    }

    /// C5: with progress already made, focus starts on
    /// the first unwatched episode rather than the top.
    private func focusNextUnwatchedIfNeeded() {
        guard progress?.hasProgress == true, let next = nextUnwatched else { return }
        focus = .episode(next)
    }

    private var progressText: String {
        guard let progress = progress, progress.hasProgress else {
            return "No episodes watched yet."
        }
        if progress.markedComplete {
            return "\(seasonName) marked watched as a whole."
        }
        if progress.isWatched, let count = episodeCount {
            return "All \(count) episodes watched."
        }
        let watched = progress.watchedEpisodes.count
        if let count = episodeCount {
            return "\(watched) of \(count) episodes watched."
        }
        return "\(watched) \(watched == 1 ? "episode" : "episodes") watched."
    }

    private func displayDate(_ raw: String) -> String {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        parser.locale = Locale(identifier: "en_US_POSIX")
        guard let date = parser.date(from: raw) else { return raw }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// On a first-ever load (nothing cached), the episode
    /// rows replace the placeholder wholesale — so when
    /// they land, announce the count and settle focus
    /// (F9 + C5). Cached loads render instantly and stay
    /// quiet.
    private func reload(announceLoad: Bool) async {
        isLoading = true
        do {
            let fresh = try await store.client.season(tmdbId: ref.tmdbId, season: season)
            seasonInfo = fresh
            store.cacheSeason(fresh)
            if announceLoad {
                Announce.post("\(fresh.episodes.count) \(fresh.episodes.count == 1 ? "episode" : "episodes") loaded for \(seasonPhrase).")
                focusNextUnwatchedIfNeeded()
            }
        } catch {
            // Keep whatever the cache gave us; with nothing
            // cached, the empty state offers a retry.
        }
        isLoading = false
    }
}
