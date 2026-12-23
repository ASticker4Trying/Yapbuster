import SwiftUI

struct WatchedView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    /// Where focus lands after a swipe delete removes the
    /// row it was on (F8).
    @AccessibilityFocusState private var focusedEntry: String?

    /// A-to-Z ordering within each section (2.0); off =
    /// the order titles were marked watched, as before.
    @State private var sortAlpha = false

    private var movies: [WatchedEntry] {
        let list = store.watched.filter { $0.type == "movie" }
        return sortAlpha
            ? list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            : list
    }
    private var shows: [WatchedEntry] {
        let list = store.watched.filter { $0.type == "tv" }
        return sortAlpha
            ? list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            : list
    }
    /// Next unwatched episode per show, keyed by entry id —
    /// drives both the deep link (C2) and the row's
    /// "Next:" line (C6).
    private var nextByShow: [String: ContinueItem] {
        Dictionary(uniqueKeysWithValues: store.continueWatching().map { ($0.ref.id, $0) })
    }

    var body: some View {
        NavigationStack {
            List {
                if !store.watched.isEmpty {
                    Picker("Sort order", selection: $sortAlpha) {
                        Text("Order added").tag(false)
                        Text("A to Z").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Sort watched list: order added, or A to Z")
                }

                if store.watched.isEmpty {
                    Text("Nothing marked watched yet. Open a movie and tap “Mark as watched”, or open a show and tick off its seasons.")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("You have not marked anything watched yet.")
                }

                if !movies.isEmpty {
                    Section("Movies") {
                        ForEach(movies) { entry in
                            NavigationLink(value: entry.ref) {
                                // Poster thumb (2.7) when a
                                // verdict for this title is
                                // cached; a designed placeholder
                                // otherwise. Decoration only.
                                HStack(alignment: .top, spacing: 12) {
                                    PosterImage(path: store.cachedVerdict(tmdbId: entry.tmdbId, type: entry.type)?.posterPath,
                                                title: entry.title, width: 46, placeholderText: .initials)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title)
                                            .font(.headline)
                                        Text("Watched \(dateText(entry.watchedDate))")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .accessibilityLabel("\(entry.title). Watched \(dateText(entry.watchedDate)).")
                            .accessibilityFocused($focusedEntry, equals: entry.id)
                        }
                        .onDelete { offsets in
                            deleteEntries(at: offsets, from: movies)
                        }
                    }
                }

                if !shows.isEmpty {
                    Section("Shows") {
                        ForEach(shows) { entry in
                            showLink(entry)
                        }
                        .onDelete { offsets in
                            deleteEntries(at: offsets, from: shows)
                        }
                    }
                }
            }
            .yapScreen()
            .navigationTitle("Watched")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Label("Settings", systemImage: "gear")
                    }
                }
            }
            .navigationDestination(for: TitleRef.self) { ref in
                TitleDetailView(ref: ref)
            }
            .navigationDestination(for: SeasonRoute.self) { route in
                SeasonDetailView(ref: route.ref, season: route.season)
            }
            .onAppear { restoreRowFocus() }
            .onChange(of: store.lastOpenedTitleID) { _, newValue in
                // A title just opened from here (2.6):
                // release this screen's focus anchor so
                // VoiceOver can't be pulled back to the
                // covered list. restoreRowFocus re-anchors
                // when he pops back.
                if newValue != nil { focusedEntry = nil }
            }
        }
    }

    /// When this screen comes back into view after a title
    /// was opened from it, put focus back on that title's
    /// row instead of the top of the list (1.9).
    private func restoreRowFocus() {
        guard let id = store.lastOpenedTitleID,
              store.watched.contains(where: { $0.id == id }) else { return }
        focusedEntry = id
    }

    /// A show row. When the show has a next unwatched
    /// episode it links straight to that season's episode
    /// list (C2); a finished show links to its title page.
    @ViewBuilder
    private func showLink(_ entry: WatchedEntry) -> some View {
        Group {
            if let next = nextByShow[entry.id] {
                NavigationLink(value: SeasonRoute(ref: entry.ref, season: next.season)) {
                    showRowContent(entry)
                }
                .accessibilityHint("Double tap to open the episode list for season \(next.season)")
            } else {
                NavigationLink(value: entry.ref) {
                    showRowContent(entry)
                }
            }
        }
        .accessibilityLabel("\(entry.title). \(showLines(entry).joined(separator: ". ")).")
        .accessibilityFocused($focusedEntry, equals: entry.id)
    }

    private func showRowContent(_ entry: WatchedEntry) -> some View {
        // Poster thumb (2.7), same source as the movie
        // rows: the cached verdict's artwork, or a
        // designed placeholder.
        HStack(alignment: .top, spacing: 12) {
            PosterImage(path: store.cachedVerdict(tmdbId: entry.tmdbId, type: entry.type)?.posterPath,
                        title: entry.title, width: 46, placeholderText: .initials)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.headline)
                ForEach(showLines(entry), id: \.self) { line in
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Swipe delete, by captured id rather than by index
    /// into a mutating array; focus lands on the row that
    /// took the deleted row's place (or the previous row
    /// if it was last), and the removal is announced (F8).
    private func deleteEntries(at offsets: IndexSet, from list: [WatchedEntry]) {
        let doomed = offsets.map { list[$0] }
        guard !doomed.isEmpty else { return }
        let doomedIds = Set(doomed.map { $0.id })
        let remaining = list.filter { !doomedIds.contains($0.id) }
        let firstIndex = offsets.min() ?? 0
        let landing = remaining.indices.contains(firstIndex)
            ? remaining[firstIndex]
            : remaining.last
        for entry in doomed {
            store.removeWatched(id: entry.id)
        }
        Announce.post(doomed.count == 1
            ? "Removed \(doomed[0].title) from watched."
            : "Removed \(doomed.count) titles from watched.")
        focusedEntry = landing?.id
    }

    /// Seasons progress, plus the next episode when there
    /// is one (C6 — trimmed from the old stack of a line
    /// per in-progress season plus overall totals; the
    /// detail lives one push away).
    private func showLines(_ entry: WatchedEntry) -> [String] {
        var lines: [String] = []
        if let progress = entry.progressLine {
            lines.append("\(entry.seasonsLine) · \(progress)")
        } else {
            lines.append(entry.seasonsLine)
        }
        if let next = nextByShow[entry.id] {
            var line = "Next: Season \(next.season), Episode \(next.episode)"
            if let name = next.episodeName, !name.isEmpty { line += ": \(name)" }
            lines.append(line)
        } else if let season = entry.inProgressSeasons.first {
            let watched = season.watchedEpisodes.count
            // Season 0 is the Specials (1.6) — named, and
            // never part of the main season lines above.
            let name = season.season == 0 ? "Specials" : "Season \(season.season)"
            if let count = store.knownEpisodeCount(entry, season: season.season) {
                lines.append("\(name) in progress · \(watched) of \(count) episodes")
            } else {
                lines.append("\(name) in progress · \(watched) \(watched == 1 ? "episode" : "episodes") watched")
            }
        }
        return lines
    }

    private func dateText(_ date: Date?) -> String {
        guard let date = date else { return "on an unknown date" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }
}
