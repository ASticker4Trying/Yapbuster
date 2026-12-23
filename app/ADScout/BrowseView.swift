import SwiftUI

/// Browse by category (2.0): TMDB's genres for movies and
/// shows, two ways in. "All titles" walks the whole genre
/// catalog — sorted by popularity, A to Z, or newest, with
/// Load more paging; the AD verdict still waits on the
/// title page, as with search. "With audio description"
/// asks the bridge for the same category pre-checked
/// against the AD listings (Popular-style: capped, cached
/// 24 hours, and slow the first time while it builds).
struct BrowseView: View {
    @EnvironmentObject private var store: ScoutStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var genres: GenresResponse?
    @State private var typeSegment = 0 // 0 = Movies, 1 = Shows
    @State private var genreId: Int?
    @State private var mode = 0 // 0 = All titles, 1 = With audio description
    @State private var sort = "popular" // popular | alpha | newest

    @State private var results: [SearchResultItem] = []
    @State private var page = 1
    @State private var totalPages = 1
    @State private var adItems: [BrowseAdItem] = []
    @State private var adSortAlpha = false
    @State private var status = "Pick a category to start browsing."
    @State private var isLoading = false
    @State private var loadToken = 0
    @AccessibilityFocusState private var focusedTitle: String?

    private var mediaType: String { typeSegment == 0 ? "movie" : "tv" }
    private var currentGenres: [GenreItem] {
        typeSegment == 0 ? (genres?.movie ?? []) : (genres?.tv ?? [])
    }
    private var shownAdItems: [BrowseAdItem] {
        adSortAlpha
            ? adItems.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            : adItems
    }

    private var genreName: String? {
        currentGenres.first { $0.id == genreId }?.name
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Movies or shows", selection: $typeSegment) {
                Text("Movies").tag(0)
                Text("Shows").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 8)
            .accessibilityLabel("Browse: movies or shows")

            Picker("Category", selection: $genreId) {
                Text("Choose a category").tag(nil as Int?)
                ForEach(currentGenres) { genre in
                    Text(genre.name).tag(Optional(genre.id))
                }
            }
            .pickerStyle(.menu)
            .padding(.horizontal)
            .padding(.top, 4)
            .accessibilityLabel("Category")

            Picker("Which titles", selection: $mode) {
                Text("All titles").tag(0)
                Text("With audio description").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 4)
            .accessibilityLabel("All titles, or only titles with audio description")

            if mode == 1 {
                Picker("Sort order", selection: $adSortAlpha) {
                    Text("Most popular").tag(false)
                    Text("A to Z").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 4)
                .accessibilityLabel("Sort order: most popular, or A to Z")
            }

            if mode == 0 {
                Picker("Sort by", selection: $sort) {
                    Text("Popular").tag("popular")
                    Text("A to Z").tag("alpha")
                    Text("Newest").tag("newest")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 4)
                .accessibilityLabel("Sort by: popular, A to Z, or newest")
            }

            List {
                if isLoading {
                    HStack {
                        ProgressView()
                        Text(mode == 1
                             ? "Checking the AD listings — the first check of a category can take a minute…"
                             : "Loading…")
                    }
                    .accessibilityLabel(mode == 1 ? "Checking the audio description listings" : "Loading")
                }
                if mode == 0 {
                    if results.isEmpty {
                        if !isLoading { Text(status).foregroundStyle(.secondary) }
                    } else {
                        ForEach(results) { item in
                            BrowseResultRow(item: item, focusedTitle: $focusedTitle)
                        }
                        if page < totalPages {
                            Button("Load more") { loadMore() }
                                .accessibilityLabel("Load more titles")
                        }
                    }
                } else {
                    if adItems.isEmpty {
                        if !isLoading { Text(status).foregroundStyle(.secondary) }
                    } else {
                        ForEach(shownAdItems) { item in
                            BrowseAdRow(item: item, focusedTitle: $focusedTitle)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .yapScreen()
        }
        .background(Theme.midnight)
        .navigationTitle("Browse")
        .task { await loadGenres() }
        .onAppear { restoreRowFocus() }
        .onChange(of: store.lastOpenedTitleID) { _, newValue in
            // A title just opened from here (2.6):
            // release this screen's focus anchor so
            // VoiceOver can't be pulled back to the
            // covered list. restoreRowFocus re-anchors
            // when he pops back.
            if newValue != nil { focusedTitle = nil }
        }
        .onChange(of: typeSegment) { _, _ in
            genreId = nil
            results = []
            adItems = []
            page = 1
            totalPages = 1
            status = "Pick a category to start browsing."
        }
        .onChange(of: genreId) { _, _ in reload() }
        .onChange(of: mode) { _, _ in reload() }
        .onChange(of: sort) { _, _ in reload() }
    }

    /// When he pops back from a title opened here,
    /// put focus back on its row (2.5 — the last list
    /// that was missing it).
    private func restoreRowFocus() {
        guard let id = store.lastOpenedTitleID else { return }
        if results.contains(where: { $0.ref.id == id })
            || shownAdItems.contains(where: { $0.ref.id == id }) {
            focusedTitle = id
        }
    }

    private func detailLine(_ item: SearchResultItem) -> String {
        if let year = item.year { return "\(item.typeLabel), \(year)" }
        return item.typeLabel
    }

    private func detailLine(_ item: BrowseAdItem) -> String {
        if let year = item.year { return "\(item.typeLabel), \(year)" }
        return item.typeLabel
    }

    private func accessibilityLine(_ item: SearchResultItem) -> String {
        if let year = item.year { return "\(item.title), \(item.typeLabel), \(year)." }
        return "\(item.title), \(item.typeLabel)."
    }

    private func loadGenres() async {
        guard genres == nil else { return }
        do {
            genres = try await store.client.genres()
        } catch {
            status = "Couldn't load the categories — check the bridge connection."
        }
    }

    /// Restart the current browse from page 1 whenever the
    /// category, mode or sort changes. The token keeps a
    /// slow AD check for a category he already left from
    /// overwriting the one he's looking at.
    private func reload() {
        loadToken += 1
        results = []
        adItems = []
        page = 1
        totalPages = 1
        guard let genreId else {
            status = "Pick a category to start browsing."
            return
        }
        let token = loadToken
        let type = mediaType
        let name = genreName ?? "this category"
        isLoading = true
        if mode == 1 {
            Task {
                do {
                    let response = try await store.client.browseAd(type: type, genreId: genreId)
                    guard token == loadToken else { return }
                    adItems = response.items
                    status = response.items.isEmpty
                        ? "No titles with audio description found in \(name) yet."
                        : ""
                    if !response.items.isEmpty {
                        Announce.post("\(response.items.count) titles with audio description in \(name).")
                    }
                } catch {
                    guard token == loadToken else { return }
                    status = "Couldn't check the AD listings — check the bridge connection."
                }
                if token == loadToken { isLoading = false }
            }
        } else {
            Task {
                do {
                    let response = try await store.client.browse(type: type, genreId: genreId, sort: sort, page: 1)
                    guard token == loadToken else { return }
                    results = response.results
                    page = response.page
                    totalPages = response.totalPages
                    status = response.results.isEmpty
                        ? "No titles in \(name)."
                        : ""
                    if !response.results.isEmpty {
                        Announce.post("\(response.results.count) titles in \(name).")
                    }
                } catch {
                    guard token == loadToken else { return }
                    status = "Couldn't load \(name) — check the bridge connection."
                }
                if token == loadToken { isLoading = false }
            }
        }
    }

    private func loadMore() {
        guard mode == 0, let genreId, page < totalPages, !isLoading else { return }
        let token = loadToken
        let next = page + 1
        isLoading = true
        Task {
            do {
                let response = try await store.client.browse(type: mediaType, genreId: genreId, sort: sort, page: next)
                guard token == loadToken else { return }
                let known = Set(results.map { $0.id })
                results.append(contentsOf: response.results.filter { !known.contains($0.id) })
                page = response.page
                totalPages = response.totalPages
                Announce.post("Loaded more titles — \(results.count) showing.")
            } catch {
                guard token == loadToken else { return }
                Announce.post("Couldn't load more titles.")
            }
            if token == loadToken { isLoading = false }
        }
    }
}

/// One "All titles" browse row, in its own struct: the
/// browse list body plus this row inline was more than
/// the type-checker would chew in reasonable time
/// (2.5 build fix).
private struct BrowseResultRow: View {
    @EnvironmentObject private var store: ScoutStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var item: SearchResultItem
    var focusedTitle: AccessibilityFocusState<String?>.Binding

    var body: some View {
        NavigationLink(value: item.ref) {
            // Poster thumb (2.7): decoration only, the
            // spoken label is unchanged.
            HStack(alignment: .top, spacing: 12) {
                PosterImage(path: item.posterPath, title: item.title,
                            width: 46, placeholderText: .initials)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.headline)
                    Text(detailLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize >= .accessibility1 ? 4 : 2)
                    }
                }
            }
        }
        .accessibilityLabel(accessibilityLine)
        .accessibilityFocused(focusedTitle, equals: item.ref.id)
        .titleRowQuickActions(ref: item.ref, store: store)
        .titleRowSwipeActions(ref: item.ref, store: store)
    }

    private var detailLine: String {
        if let year = item.year { return "\(item.typeLabel), \(year)" }
        return item.typeLabel
    }

    private var accessibilityLine: String {
        if let year = item.year { return "\(item.title), \(item.typeLabel), \(year)." }
        return "\(item.title), \(item.typeLabel)."
    }
}

/// One "With audio description" browse row — same
/// extraction as BrowseResultRow.
private struct BrowseAdRow: View {
    @EnvironmentObject private var store: ScoutStore
    var item: BrowseAdItem
    var focusedTitle: AccessibilityFocusState<String?>.Binding

    var body: some View {
        NavigationLink(value: item.ref) {
            // Poster thumb with the AD badge (2.7): every
            // row on this list is AD-confirmed, so the
            // badge is earned; the services line also
            // turns gold, and says the same words aloud.
            HStack(alignment: .top, spacing: 12) {
                PosterImage(path: item.posterPath, title: item.title,
                            width: 46, badge: true, placeholderText: .initials)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.headline)
                    Text(detailLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(item.servicesLine)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundStyle(Theme.gold)
                }
            }
        }
        .accessibilityLabel("\(item.title), \(detailLine). \(item.servicesLine).")
        .accessibilityFocused(focusedTitle, equals: item.ref.id)
        .titleRowQuickActions(ref: item.ref, store: store)
        .titleRowSwipeActions(ref: item.ref, store: store)
    }

    private var detailLine: String {
        if let year = item.year { return "\(item.typeLabel), \(year)" }
        return item.typeLabel
    }
}
