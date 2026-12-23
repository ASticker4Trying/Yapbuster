import SwiftUI

/// "Popular with audio description": the bridge's lists of
/// the most popular movies and shows confirmed to have AD,
/// in TMDB popularity order. Opens on the last good fetch
/// (cached in the snapshot) and refreshes in the background;
/// tapping a row opens the usual title detail screen.
struct PopularView: View {
    @EnvironmentObject private var store: ScoutStore
    @State private var segment = 0 // 0 = Movies, 1 = Shows
    @State private var isLoading = false
    /// Focus anchor so a segment switch — which swaps the
    /// whole list — lands on the new list's first row
    /// instead of dropping focus (F5).
    @AccessibilityFocusState private var focusedItem: Int?
    /// A-to-Z ordering (2.1); off = the bridge's order
    /// (popularity / most recent), as before.
    @State private var sortAlpha = false

    private var movies: [PopularItem] { store.popularCache?.movies ?? [] }
    private var shows: [PopularItem] { store.popularCache?.shows ?? [] }
    private var hasContent: Bool { !movies.isEmpty || !shows.isEmpty }
    private var currentItems: [PopularItem] {
        let list = segment == 0 ? movies : shows
        return sortAlpha
            ? list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            : list
    }
    private var currentType: String { segment == 0 ? "movie" : "tv" }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Movies or shows", selection: $segment) {
                Text("Movies").tag(0)
                Text("Shows").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .accessibilityLabel("Popular titles: movies or shows")

            Picker("Sort order", selection: $sortAlpha) {
                Text("Bridge order").tag(false)
                Text("A to Z").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)
            .accessibilityLabel("Sort order: bridge order, or A to Z")

            List {
                if isLoading && !hasContent {
                    HStack {
                        ProgressView()
                        Text("Loading popular titles…")
                    }
                    .accessibilityLabel("Loading popular titles")
                } else if !hasContent {
                    Text("Couldn't load the popular list — check the bridge connection.")
                        .foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                        .accessibilityLabel("Retry loading the popular list")
                } else if currentItems.isEmpty {
                    Text(segment == 0
                         ? "No popular movies with audio description right now."
                         : "No popular shows with audio description right now.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(currentItems) { item in
                        NavigationLink(value: item.ref(as: currentType)) {
                            // Poster thumb with the AD badge
                            // (2.7): this whole list is
                            // AD-confirmed. Decoration only;
                            // the spoken label is unchanged.
                            HStack(alignment: .top, spacing: 12) {
                                PosterImage(path: item.posterPath, title: item.title,
                                            width: 46, badge: true, placeholderText: .initials)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.headline)
                                    Text(detailLine(item))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityLabel(accessibilityLine(item))
                        .accessibilityFocused($focusedItem, equals: item.id)
                        .titleRowQuickActions(ref: item.ref(as: currentType), store: store)
                        .titleRowSwipeActions(ref: item.ref(as: currentType), store: store)
                    }
                }
            }
            .listStyle(.plain)
            .yapScreen()
        }
        .background(Theme.midnight)
        .navigationTitle("Popular with AD")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { restoreRowFocus() }
        .onChange(of: store.lastOpenedTitleID) { _, newValue in
            // A title just opened from here (2.6):
            // release this screen's focus anchor so
            // VoiceOver can't be pulled back to the
            // covered list. restoreRowFocus re-anchors
            // when he pops back.
            if newValue != nil { focusedItem = nil }
        }
        .task { await load() }
        .onChange(of: segment) { _, newSegment in
            // The list under the user just changed: say
            // which list this is and land focus on its
            // first row (F5).
            let items = newSegment == 0 ? movies : shows
            if let first = items.first {
                focusedItem = first.id
                Announce.post(newSegment == 0
                    ? "Movies. \(items.count) popular movies with audio description."
                    : "Shows. \(items.count) popular shows with audio description.")
            } else {
                Announce.post(newSegment == 0
                    ? "No popular movies with audio description right now."
                    : "No popular shows with audio description right now.")
            }
        }
    }

    /// When he pops back from a title opened here, put
    /// focus back on its row instead of the top of the
    /// list (1.9).
    private func restoreRowFocus() {
        guard let id = store.lastOpenedTitleID,
              let match = currentItems.first(where: { $0.ref(as: currentType).id == id })
        else { return }
        focusedItem = match.id
    }

    private func detailLine(_ item: PopularItem) -> String {
        if let year = item.year { return "\(year) · \(item.servicesLine)" }
        return item.servicesLine
    }

    private func accessibilityLine(_ item: PopularItem) -> String {
        var parts = [item.title]
        if let year = item.year { parts.append(String(year)) }
        parts.append(item.servicesLine)
        return parts.joined(separator: ". ") + "."
    }

    /// Always re-fetches so the lists stay current; the
    /// cached lists stay on screen while it loads, and a
    /// failed fetch just leaves them (or the empty state)
    /// in place. The store only swaps the cache when the
    /// answer actually changed (F5).
    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        await store.refreshPopular()
        isLoading = false
    }
}
