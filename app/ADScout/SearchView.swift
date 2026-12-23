import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var results: [SearchResultItem] = []
    @State private var status = "Type a title, then tap Search."
    @State private var isSearching = false
    /// Result type filter (2.0): 0 = all, 1 = movies,
    /// 2 = shows. Applied on the phone — the bridge now
    /// returns up to 40 merged results.
    @State private var typeFilter = 0
    /// Endless search (2.1): which bridge page is loaded,
    /// whether deeper pages exist, and the in-flight guard
    /// for page pulls (the first search uses isSearching).
    @State private var searchPage = 1
    @State private var hasMore = false
    @State private var isLoadingMore = false
    /// Focus lands on the first result when a search
    /// completes (F4).
    @AccessibilityFocusState private var focusedResult: String?

    var body: some View {
        NavigationStack {
            VStack {
                HStack {
                    TextField("Movie or show title", text: $query)
                        .textInputAutocapitalization(.words)
                        .accessibilityLabel("Search for a movie or show")
                        .onSubmit { runSearch() }
                    Button("Search") { runSearch() }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.gold)
                        .foregroundStyle(Theme.onGold)
                        .frame(minHeight: 44)
                        .padding(.horizontal, 8)
                        .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                }
                .padding(.horizontal)
                .padding(.top, 8)

                if !results.isEmpty {
                    Picker("Filter results", selection: $typeFilter) {
                        Text("All").tag(0)
                        Text("Movies").tag(1)
                        Text("Shows").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    .padding(.top, 4)
                    .accessibilityLabel("Filter results: all, movies, or shows")
                }

                List {
                    // The spinner lives inside the list, so
                    // it never pushes the search bar and the
                    // results around (F4).
                    if isSearching {
                        HStack {
                            ProgressView()
                            Text("Searching…")
                        }
                        .accessibilityLabel("Searching")
                    }
                    if results.isEmpty {
                        Text(status)
                            .foregroundStyle(.secondary)
                        if !isSearching && !store.recentSearches.isEmpty {
                            Section("Recent searches") {
                                ForEach(store.recentSearches, id: \.self) { recent in
                                    Button(recent) {
                                        query = recent
                                        runSearch()
                                    }
                                    .accessibilityLabel("Search again for \(recent)")
                                }
                                Button("Clear recent searches", role: .destructive) {
                                    store.clearRecentSearches()
                                }
                            }
                        }
                    } else if filteredResults.isEmpty {
                        Text(typeFilter == 1 ? "No movies in these results." : "No shows in these results.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredResults) { item in
                            NavigationLink(value: item.ref) {
                                // A poster thumb joins the row
                                // (2.7) — decoration only; the
                                // label below is word-for-word
                                // the 2.6 one. The thumb wears
                                // the AD badge when the cached
                                // verdict already knows this
                                // title has description, the
                                // same fact the gold line states.
                                HStack(alignment: .top, spacing: 12) {
                                    PosterImage(path: item.posterPath, title: item.title,
                                                width: 46, badge: adBadge(item) != nil,
                                                placeholderText: .initials)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.headline)
                                        Text(detailLine(item))
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                        if let badge = adBadge(item) {
                                            Text(badge)
                                                .font(.subheadline)
                                                .fontWeight(.semibold)
                                                .foregroundStyle(Theme.gold)
                                        }
                                        if let overview = item.overview, !overview.isEmpty {
                                            Text(overview)
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(dynamicTypeSize >= .accessibility1 ? 4 : 2)
                                        }
                                    }
                                }
                            }
                            .accessibilityLabel(accessibilityLine(item))
                            .accessibilityFocused($focusedResult, equals: item.id)
                            .titleRowQuickActions(ref: item.ref, store: store)
                            .titleRowSwipeActions(ref: item.ref, store: store)
                        }
                        if hasMore {
                            Button("Load more results") { loadMore() }
                                .disabled(isLoadingMore)
                                .accessibilityLabel("Load more results")
                                .onAppear { loadMore() }
                        }
                        if isLoadingMore {
                            HStack {
                                ProgressView()
                                Text("Loading more…")
                            }
                            .accessibilityLabel("Loading more results")
                        }
                    }
                }
                .listStyle(.plain)
                .yapScreen()
            }
            .background(Theme.midnight)
            .navigationTitle("Search")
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
                if newValue != nil { focusedResult = nil }
            }
            .onChange(of: store.pendingSearch) { _, newValue in
                guard let seeded = newValue, !seeded.isEmpty else { return }
                store.pendingSearch = nil
                query = seeded
                runSearch()
            }
        }
    }

    /// When this screen comes back into view after a title
    /// was opened from it, put focus back on that title's
    /// row instead of the top of the list (1.9).
    private func restoreRowFocus() {
        guard let id = store.lastOpenedTitleID,
              results.contains(where: { $0.id == id }) else { return }
        focusedResult = id
    }

    private func detailLine(_ item: SearchResultItem) -> String {
        if let year = item.year { return "\(item.typeLabel), \(year)" }
        return item.typeLabel
    }

    private func accessibilityLine(_ item: SearchResultItem) -> String {
        var line = item.title + ", " + item.typeLabel
        if let year = item.year { line += ", \(year)" }
        line += "."
        if let badge = adBadge(item) { line += " " + badge + "." }
        return line
    }

    private var filteredResults: [SearchResultItem] {
        switch typeFilter {
        case 1: return results.filter { $0.type == "movie" }
        case 2: return results.filter { $0.type == "tv" }
        default: return results
        }
    }

    /// AD badge for a result the app already holds a verdict
    /// for (2.0): no new bridge calls — the verdict cache
    /// either knows this title or it doesn't.
    private func adBadge(_ item: SearchResultItem) -> String? {
        guard let verdict = store.cachedVerdict(tmdbId: item.tmdbId, type: item.type),
              verdict.adp.status == "found" else { return nil }
        return verdict.adp.services.isEmpty
            ? "Audio description available"
            : "AD on: \(verdict.adp.services.joined(separator: ", "))"
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !isSearching else { return }
        isSearching = true
        status = "Searching…"
        searchPage = 1
        hasMore = false
        Task {
            do {
                let response = try await store.client.search(query: trimmed, page: 1)
                let found = response.results
                results = found
                hasMore = response.more
                if !found.isEmpty { store.noteSearch(trimmed) }
                if found.isEmpty {
                    status = "No matches for “\(trimmed)”."
                    Announce.post("No matches for \(trimmed).")
                } else {
                    status = "Type a title, then tap Search."
                    // Say the outcome and put focus on the
                    // first result, instead of leaving the
                    // user to swipe down and discover it (F4).
                    Announce.post("\(found.count) \(found.count == 1 ? "result" : "results") for \(trimmed).")
                    focusedResult = found.first?.id
                }
            } catch {
                results = []
                status = "Couldn't reach the bridge. Check the address and key in Settings, and that the PC is on."
                Announce.post("Couldn't reach the bridge.")
            }
            isSearching = false
        }
    }

    /// Pull the next page of this search (2.1): fired by
    /// the Load more button and automatically when that
    /// button scrolls into view, so swiping to the end of
    /// the results just keeps going.
    private func loadMore() {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard hasMore, !isSearching, !isLoadingMore, !trimmed.isEmpty else { return }
        isLoadingMore = true
        let next = searchPage + 1
        Task {
            do {
                let response = try await store.client.search(query: trimmed, page: next)
                let known = Set(results.map { $0.id })
                let fresh = response.results.filter { !known.contains($0.id) }
                results.append(contentsOf: fresh)
                searchPage = next
                hasMore = response.more
                Announce.post(fresh.isEmpty
                    ? "No more results."
                    : "\(results.count) results now showing.")
            } catch {
                Announce.post("Couldn't load more results.")
            }
            isLoadingMore = false
        }
    }
}
