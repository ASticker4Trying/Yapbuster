import SwiftUI

/// The offline verdict history (1.7; full history 1.8):
/// every title whose verdict was fetched, newest first,
/// each with its verdict summary and when it was last
/// checked, searchable by title. Opening one goes to the
/// normal title page, which shows the cached verdict
/// first — with the "last known answers" honesty line
/// when the bridge can't be reached — and refreshes it
/// when it can.
struct RecentlyViewedView: View {
    @EnvironmentObject private var store: ScoutStore
    @State private var searchText = ""
    /// Where focus lands when he pops back from a history
    /// entry's title page (1.9).
    @AccessibilityFocusState private var focusedEntry: String?

    /// The history rows on screen: the whole history, or
    /// just the titles matching the search field.
    private var shown: [RecentEntry] {
        guard !searchText.isEmpty else { return store.recentlyViewed }
        return store.recentlyViewed.filter {
            $0.title.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        List {
            if store.recentlyViewed.isEmpty {
                Text("Nothing here yet. Titles you check will be kept here with their verdicts, so you can re-open them even when your PC is off.")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("No recently viewed titles yet. Titles you check will appear here.")
            } else if shown.isEmpty {
                Text("No titles in your history match \u{201C}\(searchText)\u{201D}.")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("No titles in your history match \(searchText).")
            } else {
                ForEach(shown) { entry in
                    NavigationLink(value: entry.ref) {
                        // Poster thumb (2.7) from the stored
                        // verdict's artwork, badged when the
                        // verdict found description — the
                        // summary line says the same thing.
                        HStack(alignment: .top, spacing: 12) {
                            PosterImage(path: entry.verdict.posterPath, title: entry.title,
                                        width: 46, badge: entry.verdict.adp.status == "found",
                                        placeholderText: .initials)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.headline)
                                Text(entry.verdict.summaryLine)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Text("Last checked \(checkedText(entry.lastChecked))")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityLabel("\(entry.title). \(entry.verdict.summaryLine). Last checked \(checkedText(entry.lastChecked)).")
                    .accessibilityFocused($focusedEntry, equals: entry.id)
                }
            }
        }
        .yapScreen()
        .navigationTitle("Recently viewed")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "Search your history")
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

    /// When this screen comes back into view after a title
    /// was opened from it, put focus back on that title's
    /// row instead of the top of the list (1.9). Only when
    /// the row is actually on screen — a search filter may
    /// be hiding it.
    private func restoreRowFocus() {
        guard let id = store.lastOpenedTitleID,
              shown.contains(where: { $0.id == id }) else { return }
        focusedEntry = id
    }

    private func checkedText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}
