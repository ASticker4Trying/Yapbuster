import SwiftUI

struct WatchlistView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    /// Where focus lands after a swipe delete removes the
    /// row it was on (F8).
    @AccessibilityFocusState private var focusedEntry: String?
    /// A-to-Z ordering (2.0); off = the order titles were
    /// added, as before.
    @State private var sortAlpha = false

    private var shownWatchlist: [WatchEntry] {
        sortAlpha
            ? store.watchlist.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            : store.watchlist
    }

    var body: some View {
        NavigationStack {
            List {
                if store.watchlist.isEmpty {
                    Text("Nothing on your watchlist yet. Open a title and tap “Add to watchlist” — Yapbuster will keep an eye on it and flag it here and on Home when audio description shows up.")
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Your watchlist is empty.")
                } else {
                    Picker("Sort order", selection: $sortAlpha) {
                        Text("Order added").tag(false)
                        Text("A to Z").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Sort watchlist: order added, or A to Z")

                    ForEach(shownWatchlist) { entry in
                        NavigationLink(value: entry.ref) {
                            // Poster thumb (2.7), wearing the
                            // AD badge when the stored verdict
                            // found description — the same
                            // fact the status line states.
                            HStack(alignment: .top, spacing: 12) {
                                PosterImage(path: entry.verdict?.posterPath, title: entry.title,
                                            width: 46, badge: entry.verdict?.adp.status == "found",
                                            placeholderText: .initials)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title)
                                        .font(.headline)
                                    Text(statusLine(entry))
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                        .accessibilityLabel("\(entry.title). \(statusLine(entry)).")
                        .accessibilityFocused($focusedEntry, equals: entry.id)
                    }
                    .onDelete { offsets in
                        deleteEntries(at: offsets)
                    }
                }
            }
            .yapScreen()
            .navigationTitle("Watchlist")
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
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Label("Settings", systemImage: "gear")
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task {
                            let fresh = await store.checkWatchlist()
                            Announce.post(fresh.isEmpty
                                ? "Check complete. Nothing new."
                                : "Check complete. \(fresh.count) new \(fresh.count == 1 ? "hit" : "hits").")
                        }
                    } label: {
                        // The label never changes (F7): while
                        // checking, the button disables and its
                        // accessibility label says "Checking
                        // watchlist", instead of the focused
                        // control's content vanishing.
                        Text("Check now")
                    }
                    .disabled(store.isChecking || store.watchlist.isEmpty)
                    .accessibilityLabel(store.isChecking ? "Checking watchlist" : "Check watchlist now")
                }
            }
        }
    }

    /// When this screen comes back into view after a title
    /// was opened from it, put focus back on that title's
    /// row instead of the top of the list (1.9).
    private func restoreRowFocus() {
        guard let id = store.lastOpenedTitleID,
              store.watchlist.contains(where: { $0.id == id }) else { return }
        focusedEntry = id
    }

    /// Swipe delete, by captured id rather than by index
    /// into a mutating array; focus lands on the row that
    /// took the deleted row's place (or the previous row
    /// if it was last), and the removal is announced (F8).
    private func deleteEntries(at offsets: IndexSet) {
        let doomed = offsets.map { shownWatchlist[$0] }
        guard !doomed.isEmpty else { return }
        let doomedIds = Set(doomed.map { $0.id })
        let remaining = store.watchlist.filter { !doomedIds.contains($0.id) }
        let firstIndex = offsets.min() ?? 0
        let landing = remaining.indices.contains(firstIndex)
            ? remaining[firstIndex]
            : remaining.last
        for entry in doomed {
            store.removeFromWatchlist(id: entry.id)
        }
        Announce.post(doomed.count == 1
            ? "Removed \(doomed[0].title) from your watchlist."
            : "Removed \(doomed.count) titles from your watchlist.")
        focusedEntry = landing?.id
    }

    private func statusLine(_ entry: WatchEntry) -> String {
        let summary = entry.verdict?.summaryLine ?? "Not checked yet"
        guard let checked = entry.lastChecked else { return summary }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return "\(summary) · checked \(formatter.localizedString(for: checked, relativeTo: Date()))"
    }
}
