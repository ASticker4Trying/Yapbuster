import SwiftUI

/// "Newly described": movies and shows that most
/// recently gained audio description, per the Audio
/// Description Project's recent additions, with the
/// services that carry their AD. Built against
/// GET /adscout/newly-described (contract in
/// docs/newly-described-endpoint.md); bridges that
/// don't serve it yet answer 404, and this screen says
/// so honestly instead of pretending the list is empty.
/// Mirrors PopularView's conventions: opens on the last
/// good fetch, segment switches announce counts and land
/// focus on the first row (F5).
struct NewlyDescribedView: View {
    @EnvironmentObject private var store: ScoutStore
    @State private var segment = 0 // 0 = Movies, 1 = Shows
    @State private var isLoading = false
    /// Set when the bridge answered 404: the endpoint
    /// isn't there yet. Only shown when there's no cache
    /// to fall back on.
    @State private var endpointMissing = false
    /// Set when a load failed with nothing cached to show.
    @State private var loadFailed = false
    @AccessibilityFocusState private var focusedItem: Int?
    /// A-to-Z ordering (2.1); off = the bridge's order
    /// (popularity / most recent), as before.
    @State private var sortAlpha = false

    private var movies: [PopularItem] { store.newlyCache?.movies ?? [] }
    private var shows: [PopularItem] { store.newlyCache?.shows ?? [] }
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
            .accessibilityLabel("Newly described titles: movies or shows")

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
                        Text("Loading newly described titles…")
                    }
                    .accessibilityLabel("Loading newly described titles")
                } else if !hasContent && endpointMissing {
                    Text("Newly described isn't available from your bridge yet — it needs a bridge update, which is coming separately.")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Newly described is not available from your bridge yet. It needs a bridge update.")
                    Button("Retry") { Task { await load() } }
                        .accessibilityLabel("Retry loading newly described titles")
                } else if !hasContent && loadFailed {
                    Text("Couldn't load the newly described list — check the bridge connection.")
                        .foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                        .accessibilityLabel("Retry loading newly described titles")
                } else if !hasContent {
                    Text("Nothing newly described right now.")
                        .foregroundStyle(.secondary)
                } else if currentItems.isEmpty {
                    Text(segment == 0
                         ? "No newly described movies right now."
                         : "No newly described shows right now.")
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
        .navigationTitle("Newly described")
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
            // Same convention as Popular (F5): say which
            // list this is and land focus on its first row.
            let items = newSegment == 0 ? movies : shows
            if let first = items.first {
                focusedItem = first.id
                Announce.post(newSegment == 0
                    ? "Movies. \(items.count) newly described \(items.count == 1 ? "movie" : "movies")."
                    : "Shows. \(items.count) newly described \(items.count == 1 ? "show" : "shows").")
            } else {
                Announce.post(newSegment == 0
                    ? "No newly described movies right now."
                    : "No newly described shows right now.")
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

    /// Re-fetches so the lists stay current; cached lists
    /// stay on screen while it loads. When the first load
    /// brings content to an empty screen, announce the
    /// counts and land focus on the first row, the way
    /// Search does when results arrive (F4).
    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        let hadContent = hasContent
        let outcome = await store.refreshNewlyDescribed()
        switch outcome {
        case .success:
            endpointMissing = false
            loadFailed = false
            if !hadContent && hasContent {
                Announce.post("\(movies.count) newly described \(movies.count == 1 ? "movie" : "movies") and \(shows.count) newly described \(shows.count == 1 ? "show" : "shows").")
                focusedItem = currentItems.first?.id
            }
        case .notAvailable:
            endpointMissing = true
            loadFailed = false
        case .failed:
            loadFailed = true
        }
        isLoading = false
    }
}
