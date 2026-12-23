import SwiftUI
import UIKit

/// Push route from a title's season row to that season's
/// episode list.
struct SeasonRoute: Hashable {
    var ref: TitleRef
    var season: Int
}

struct TitleDetailView: View {
    @EnvironmentObject private var store: ScoutStore
    @EnvironmentObject private var player: VaultPlayer
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let ref: TitleRef

    @State private var verdict: TitleVerdict?
    @State private var isLoading = true
    @State private var loadFailed = false
    /// Set when the season-0 probe finds episodes: the
    /// show has specials worth listing (1.6).
    @State private var specialsFound = false
    /// This title's vault items already on the PC (2.2).
    @State private var pcVaultItems: [VaultLibraryItem] = []
    @State private var recommendations: [RecommendationItem] = []

    /// Where VoiceOver focus lands: on the heading when
    /// the page appears (1.9 — the heading is built from
    /// the ref alone, so it is there to land on from the
    /// first frame, whatever the fetch does), and after an
    /// action replaces the control it was standing on (the
    /// watchlist and watched buttons swap identity when
    /// tapped — F3).
    private enum FocusTarget: Hashable {
        case heading
        case watchlistAction
        case watchedAction
    }
    @AccessibilityFocusState private var focus: FocusTarget?

    /// When this page opened (2.7.2): the settle window
    /// for focus re-claims is measured from here.
    @State private var appearedAt = Date()

    private var onWatchlist: Bool {
        store.watchEntry(tmdbId: ref.tmdbId, type: ref.type) != nil
    }

    private var watchedEntry: WatchedEntry? {
        store.watchedEntry(tmdbId: ref.tmdbId, type: ref.type)
    }

    private var totalSeasons: Int? {
        verdict?.seasons ?? watchedEntry?.totalSeasons
    }

    /// Whether this show has a Specials season (season 0)
    /// to list: the probe found episodes, a cached episode
    /// list for season 0 is non-empty, or he already has
    /// specials progress. Shows with no season 0 simply
    /// never satisfy any of these.
    private var hasSpecials: Bool {
        if specialsFound { return true }
        if watchedEntry?.progress(for: 0) != nil { return true }
        if let cached = store.cachedSeason(tmdbId: ref.tmdbId, season: 0) {
            return !cached.episodes.isEmpty
        }
        return false
    }

    /// The verdict actions act on; falls back to a stub
    /// built from what we already know when the bridge is
    /// unreachable, so watchlist and watched still work.
    private var actionVerdict: TitleVerdict {
        verdict ?? TitleVerdict(tmdbId: ref.tmdbId, type: ref.type,
                                 title: ref.title, year: ref.year,
                                 seasons: totalSeasons)
    }

    var body: some View {
        List {
            // The backdrop card (2.7): pure decoration,
            // hidden from VoiceOver, so the heading below
            // is still the first thing focus meets — the
            // picture just fills the top of the screen for
            // sighted eyes, melting into the page.
            Section {
                PosterImage(path: verdict?.backdropPath ?? ref.backdropPath,
                            title: ref.title, aspect: 16.0 / 9.0)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            Section {
                // The loading and failure lines live INSIDE
                // the heading element (2.1): as separate rows
                // they appeared and vanished mid-load, and
                // every row that swaps while VoiceOver is
                // landing is a chance for focus to fall off
                // the page. One element, updating in place.
                HStack(alignment: .top, spacing: 12) {
                    // The poster beside the title (2.7):
                    // decoration, outside the spoken label
                    // (which is set explicitly below).
                    PosterImage(path: verdict?.posterPath ?? ref.posterPath,
                                title: ref.title, width: 54,
                                badge: verdict?.adp.status == "found",
                                placeholderText: .initials)
                    VStack(alignment: .leading, spacing: 4) {
                    Text(ref.title)
                        .font(.title3)
                        .fontWeight(.semibold)
                    Text(headerLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if isLoading {
                        Text("Checking audio description sources…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if loadFailed {
                        Text(verdict == nil
                             ? "Couldn't reach the bridge just now."
                             : "Showing last known answers — the bridge couldn't be reached just now.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(headingLabel)
                .accessibilityFocused($focus, equals: .heading)
            }

            // Keep track sits directly under the header
            // (C1): Add to watchlist and Mark as watched are
            // the most-used actions on this screen, and used
            // to live below the whole verdict — including
            // every Audio Vault link.
            Section("Keep track") {
                if onWatchlist {
                    Text("On your watchlist")
                        .foregroundStyle(.primary)
                        .accessibilityLabel("\(ref.title) is on your watchlist")
                    Button("Remove from watchlist", role: .destructive) {
                        store.removeFromWatchlist(tmdbId: ref.tmdbId, type: ref.type)
                        Announce.post("Removed \(ref.title) from your watchlist.")
                        focus = .watchlistAction
                    }
                    .accessibilityLabel("Remove \(ref.title) from watchlist")
                    .accessibilityFocused($focus, equals: .watchlistAction)
                } else {
                    Button("Add to watchlist") {
                        store.addToWatchlist(actionVerdict)
                        Announce.post("Added \(ref.title) to your watchlist.")
                        focus = .watchlistAction
                    }
                    .accessibilityLabel("Add \(ref.title) to watchlist")
                    .accessibilityFocused($focus, equals: .watchlistAction)
                }

                if ref.type == "movie" {
                    if let entry = watchedEntry, entry.watchedDate != nil {
                        Button("Watched ✓ — tap to undo") {
                            _ = store.toggleWatchedMovie(actionVerdict)
                            Announce.post("\(ref.title) marked as not watched.")
                            focus = .watchedAction
                        }
                        .accessibilityLabel("You watched \(ref.title) on \(dateText(entry.watchedDate)). Tap to mark not watched.")
                        .accessibilityFocused($focus, equals: .watchedAction)
                    } else {
                        Button("Mark as watched") {
                            _ = store.toggleWatchedMovie(actionVerdict)
                            Announce.post("\(ref.title) marked as watched.")
                            focus = .watchedAction
                        }
                        .accessibilityLabel("Mark \(ref.title) as watched")
                        .accessibilityFocused($focus, equals: .watchedAction)
                    }
                }
            }

            // About is always present (F1): the row's text
            // updates in place instead of a whole section
            // appearing above everything else mid-load.
            Section("About") {
                Text(aboutText)
                    .accessibilityLabel(aboutText)
                if ref.type == "tv", let status = verdict?.showStatus, !status.isEmpty {
                    Text(status)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Series status: \(status)")
                }
            }

            Section("Audio description") {
                // The verdict banner (2.7): when description
                // was found, this row becomes the gold
                // ticket — black text on Marquee Gold. The
                // words are the same words, spoken the same
                // way; only the paint changed.
                Text(adpText)
                    .accessibilityLabel(adpText)
                    .fontWeight(verdict?.adp.status == "found" ? .semibold : .regular)
                    .foregroundStyle(verdict?.adp.status == "found" ? Theme.onGold : Color.primary)
                    .listRowBackground(verdict?.adp.status == "found" ? Theme.gold : Theme.surface)
            }

            // Ranked routes (1.7): only when he has picked
            // his services in Settings. With none picked,
            // this section never appears and the page
            // behaves exactly as before.
            if !bestWayLines.isEmpty {
                Section("Best way to watch") {
                    ForEach(bestWayLines, id: \.self) { line in
                        Text(line)
                            .accessibilityLabel(line)
                    }
                }
            }

            // Watch in Stremio (1.8): the verdict's natural
            // next step — hand this title to Stremio by its
            // IMDb id. Shown whenever the verdict carries
            // one, whether or not his services ranked a
            // best way above.
            if let imdbId = verdict?.imdbId, !imdbId.isEmpty {
                Section {
                    Button {
                        openInStremio(imdbId: imdbId)
                    } label: {
                        Label("Watch in Stremio", systemImage: "play.circle")
                    }
                    .accessibilityLabel("Watch \(ref.title) in Stremio")
                    .accessibilityHint("Opens \(ref.title) in the Stremio app, or in Stremio on the web if the app isn't installed")
                }
            }

            vaultSections

            downloadedResumeSection
            downloadedVaultSections
            moreLikeThisSection

            Section("Your Stremio") {
                Text(stremioText)
                    .accessibilityLabel(stremioText)
                if verdict?.stremio.foundName != nil {
                    Text("The release name suggests audio description — Stremio can't confirm it before playback.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            // Regional availability (1.7): TMDB's provider
            // list for the region picked in Settings.
            // Availability only — the honesty line under the
            // list says what it does and doesn't prove.
            Section("Watch in \(ScoutRegion.name(for: store.region))") {
                providersContent
            }

            if ref.type == "tv" {
                Section("Seasons") {
                    // Specials (season 0) list first when
                    // the show has them; they keep their
                    // own tracking and never count toward
                    // the main season totals.
                    if hasSpecials {
                        seasonRow(0)
                    }
                    if let total = totalSeasons, total > 0 {
                        ForEach(1...total, id: \.self) { season in
                            seasonRow(season)
                        }
                    } else if !hasSpecials {
                        Text("Season count unavailable.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .yapScreen()
        .task(id: ref.id) {
            recommendations = (try? await store.client.recommendations(tmdbId: ref.tmdbId, type: ref.type)) ?? []
        }
        .navigationTitle(ref.title)
        .navigationBarTitleDisplayMode(.inline)
        // No navigationDestination here (1.9): destinations
        // are registered once, at each NavigationStack's
        // root. Registering SeasonRoute again inside this
        // view duplicated the Home and Watched stacks' root
        // registrations — two destinations for one type in
        // a stack is unsupported and made pushes erratic.
        .task {
            store.clearHits(tmdbId: ref.tmdbId, type: ref.type)
            // Remember the opening for the lists: when he
            // pops back, focus returns to this title's row
            // (1.9).
            store.lastOpenedTitleID = ref.id
            if let cached = store.cachedVerdict(tmdbId: ref.tmdbId, type: ref.type) {
                verdict = cached
            }
            // ONE focus claim (2.6), made once the first
            // load has landed and the push transition has
            // settled — see claimFocusOnHeading(). The
            // 1.9–2.1 approach landed early and re-landed
            // after every restructure; those repeated
            // yanks, plus the covered list still holding
            // its own focus anchor, are what stranded
            // VoiceOver on the previous screen (the "hit
            // Back to see the page" bug). The lists now
            // release their anchors when a title opens.
            let loadStarted = Date()
            _ = await reload()
            let waited = Date().timeIntervalSince(loadStarted)
            if waited < 0.6 {
                try? await Task.sleep(nanoseconds: UInt64((0.6 - waited) * 1_000_000_000))
            }
            claimFocusOnHeading()
            if ref.type == "tv" {
                await probeSpecials()
            }
            if let items = try? await store.client.vaultLibrary() {
                pcVaultItems = items.filter { $0.tmdbId == ref.tmdbId }
            }
        }
        // Early focus claim (2.7.2): the heading exists
        // from the first frame, so land on it once the
        // push settles — don't make VoiceOver wait for
        // the slowest fetch on the page. The post-load
        // claim in the task above still runs.
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            claimFocusOnHeading()
        }
        // Settle re-claims (2.7.2): sections that land
        // late — recommendations, the PC vault list, a
        // specials probe — rebuild the list and can knock
        // focus off the page entirely. Re-land the heading
        // claim when one lands, but only inside the
        // settle window, so a claim never yanks him back
        // after he has started swiping.
        .onChange(of: recommendations.count) { _, _ in
            reclaimFocusIfSettling()
        }
        .onChange(of: pcVaultItems.count) { _, _ in
            reclaimFocusIfSettling()
        }
        .onChange(of: specialsFound) { _, _ in
            reclaimFocusIfSettling()
        }
        // Changing the region in Settings re-asks the
        // bridge, so the Watch-in section matches the
        // region it names (1.7).
        .onChange(of: store.region) { _, _ in
            Task { _ = await reload() }
        }

    }

    // MARK: - Best way to watch (1.7)

    /// The ranked routes, best first: ADP services he has,
    /// then genuinely free-with-ads ADP services, then the
    /// rest of the ADP list in its listed order, then
    /// Audio Vault, then his Stremio. Empty when he has
    /// picked no services, or when no described route was
    /// found at all.
    private var bestWayLines: [String] {
        guard !store.myServices.isEmpty, let verdict = verdict else { return [] }
        var lines: [String] = []
        if verdict.adp.status == "found" {
            let services = verdict.adp.services
            let owned = services.filter { ServiceCatalog.isOwned($0, myServices: store.myServices) }
            let free = services.filter { !owned.contains($0) && ServiceCatalog.isFree($0) }
            let rest = services.filter { !owned.contains($0) && !free.contains($0) }
            for service in owned {
                lines.append("On \(service), which you have — with audio description")
            }
            for service in free {
                lines.append("On \(service), free with ads — with audio description")
            }
            for service in rest {
                lines.append("Also with audio description on \(service)")
            }
        }
        if verdict.vault.status == "found" {
            let count = verdict.vault.versions.count
            lines.append(count == 1
                ? "On Audio Vault — 1 version to download"
                : "On Audio Vault — \(count) versions to download")
        }
        if let name = verdict.stremio.foundName {
            lines.append("Your Stremio has an AD-tagged release: \(name)")
        }
        return lines
    }

    // MARK: - Watch in Stremio (1.8)

    /// Stremio calls shows "series"; the bridge and TMDB
    /// call them "tv".
    private var stremioType: String {
        ref.type == "tv" ? "series" : "movie"
    }

    /// Opens this title in the Stremio app when it is
    /// installed, and in web Stremio when it isn't. The
    /// stremio scheme is declared under
    /// LSApplicationQueriesSchemes in the app info, which
    /// is what lets canOpenURL answer honestly.
    private func openInStremio(imdbId: String) {
        let path = "detail/\(stremioType)/\(imdbId)"
        if let appURL = URL(string: "stremio:///\(path)"),
           UIApplication.shared.canOpenURL(appURL) {
            UIApplication.shared.open(appURL)
        } else if let webURL = URL(string: "https://web.stremio.com/#/\(path)") {
            UIApplication.shared.open(webURL)
        }
    }

    // MARK: - Regional availability (1.7)

    @ViewBuilder
    private var providersContent: some View {
        if let providers = verdict?.providers, providers.region == store.region {
            switch providers.status {
            case "found":
                if !providers.flatrate.isEmpty {
                    providerLine("Stream", providers.flatrate)
                }
                if !providers.ads.isEmpty {
                    providerLine("Free with ads", providers.ads)
                }
                if !providers.rent.isEmpty {
                    providerLine("Rent", providers.rent)
                }
                if !providers.buy.isEmpty {
                    providerLine("Buy", providers.buy)
                }
                Text("Availability in \(ScoutRegion.name(for: providers.region)) from TMDB — it doesn't confirm audio description there. The audio description verdict above is from the US listings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            case "none":
                Text("No providers listed for \(ScoutRegion.name(for: store.region)).")
                    .foregroundStyle(.secondary)
            default:
                Text("Couldn't check availability for \(ScoutRegion.name(for: store.region)).")
                    .foregroundStyle(.secondary)
            }
        } else {
            Text(isLoading ? "Checking…" : "Couldn't check availability for \(ScoutRegion.name(for: store.region)).")
                .foregroundStyle(.secondary)
        }
    }

    private func providerLine(_ label: String, _ names: [String]) -> some View {
        let text = "\(label): \(names.joined(separator: ", "))"
        return Text(text)
            .accessibilityLabel(text)
    }

    /// Asks the bridge for season 0 once, so shows with
    /// specials grow a Specials row and shows without one
    /// never show an empty row. The bridge caches the
    /// answer server-side, and a found list is cached in
    /// the snapshot like any other season's.
    private func probeSpecials() async {
        if let cached = store.cachedSeason(tmdbId: ref.tmdbId, season: 0) {
            specialsFound = !cached.episodes.isEmpty
            return
        }
        guard let response = try? await store.client.season(tmdbId: ref.tmdbId, season: 0) else {
            return // unreachable or no season 0: no row
        }
        if !response.episodes.isEmpty {
            store.cacheSeason(response)
            specialsFound = true
        }
    }

    // MARK: - Audio Vault (grouped by season, C4)

    /// One season's worth of Vault versions, or the whole
    /// list when no label names a season (movies, single
    /// downloads).
    private struct VaultGroup: Identifiable {
        var season: Int?
        var versions: [VaultVersion]

        var id: String { season.map { "season-\($0)" } ?? "all" }
        var header: String {
            season.map { "Audio Vault — Season \($0)" } ?? "Audio Vault"
        }
    }

    /// The Vault section(s): one section per season for
    /// series, so the VoiceOver rotor's headings can jump
    /// straight to a season instead of swiping through
    /// every earlier download. While no verdict has
    /// landed (or nothing was found), a single section
    /// with placeholder text keeps the skeleton constant
    /// (F1).
    @ViewBuilder
    private var vaultSections: some View {
        if let vault = verdict?.vault, vault.status == "found", !vault.versions.isEmpty {
            ForEach(vaultGroups(vault.versions)) { group in
                Section(group.header) {
                    ForEach(group.versions) { version in
                        vaultRow(version)
                    }
                }
            }
        } else {
            Section("Audio Vault") {
                Text(vaultText)
                    .accessibilityLabel(vaultText)
            }
        }
    }

    private func vaultRow(_ version: VaultVersion) -> some View {
        Group {
            if let url = URL(string: version.url) {
                NavigationLink {
                    VaultBrowserView(
                        startURL: url,
                        context: VaultContext(
                            title: ref.title,
                            type: ref.type,
                            season: vaultSeason(of: version.label),
                            label: version.label,
                            tmdbId: ref.tmdbId
                        )
                    )
                } label: {
                    vaultRowLabel(version)
                }
                .accessibilityLabel("Open \(version.label) in the Audio Vault browser. Downloads stay inside Yapbuster.")
            } else {
                Text(version.label)
            }
        }
    }

    /// Episodes of THIS title already downloaded (2.2) —
    /// on the phone and on the PC — ready to play without
    /// leaving the page.
    @ViewBuilder
    private var downloadedVaultSections: some View {
        let local = store.vaultLocal.filter { $0.tmdbId == ref.tmdbId }
        if !local.isEmpty {
            Section("Downloaded — on this iPhone") {
                ForEach(local) { item in
                    ForEach(Array(item.episodes.enumerated()), id: \.element.id) { ix, ep in
                        let watched = downloadedWatched(item.type, item.season, item.tmdbId, ep.name, ix, item.episodes.count)
                        Button("Play \(ep.name)") {
                            player.play(queue: VaultQueueBuilder.localQueue(store: store, item: item),
                                        startingAt: ix)
                            player.showPlayer = true
                        }
                        .accessibilityLabel("Play \(ep.name). \(store.vaultProgressText(forKey: "local:\(item.id):\(ep.file)"))" + (watched ? " Watched." : ""))
                    }
                }
            }
        }
        if !pcVaultItems.isEmpty {
            Section("Downloaded — on my PC") {
                ForEach(pcVaultItems) { item in
                    ForEach(Array(item.episodes.enumerated()), id: \.element.id) { ix, ep in
                        let watched = downloadedWatched(item.type, item.season, item.tmdbId, ep.name, ix, item.episodes.count)
                        Button("Play \(ep.name)") {
                            player.play(queue: VaultQueueBuilder.pcQueue(store: store, item: item),
                                        startingAt: ix)
                            player.showPlayer = true
                        }
                        .accessibilityLabel("Play \(ep.name), streamed from your PC. \(store.vaultProgressText(forKey: "pc:\(item.id):\(ep.id)"))" + (watched ? " Watched." : ""))
                    }
                }
            }
        }
    }

    /// Shared watched state for a downloaded episode on
    /// this page (2.3) — the same store the checklist
    /// edits, so a tick here or there never disagrees.
    private func downloadedWatched(_ type: String, _ season: Int?, _ tmdbId: Int?,
                                   _ episodeName: String, _ index: Int, _ count: Int) -> Bool {
        guard let tmdbId, tmdbId > 0 else { return false }
        if type == "movie" {
            return store.isVaultMovieWatched(tmdbId: tmdbId, type: type)
        }
        guard let season else { return false }
        let episode = VaultQueueBuilder.episodeNumber(name: episodeName, fallback: index + 1)
        return store.isVaultEpisodeWatched(tmdbId: tmdbId, type: type, season: season, episode: episode)
    }

    /// "Start where I am" (2.6): one row over this
    /// title's downloaded episodes — resume the episode
    /// in progress, or play the next unwatched one — and
    /// the rest of that season queues behind it.
    @ViewBuilder
    private var downloadedResumeSection: some View {
        let local = store.vaultLocal.filter { $0.tmdbId == ref.tmdbId }
        if !local.isEmpty || !pcVaultItems.isEmpty {
            if let spot = VaultQueueBuilder.resumeSpot(
                store: store,
                queues: VaultQueueBuilder.queues(store: store, local: local, pc: pcVaultItems)
            ) {
                let playable = spot.queue[spot.index]
                let detail = VaultQueueBuilder.spotDetail(spot)
                Section("Continue") {
                    // The big gold Play/Resume (2.7): the
                    // row itself is the gold button face.
                    // Same button, same label, same action.
                    Button {
                        player.play(queue: spot.queue, startingAt: spot.index)
                        player.showPlayer = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(spot.isResume ? "Resume" : "Play") \(playable.episodeName)")
                                .fontWeight(.bold)
                                .foregroundStyle(Theme.onGold)
                            Text(detail)
                                .font(.footnote)
                                .foregroundStyle(Theme.onGold.opacity(0.75))
                        }
                    }
                    .accessibilityLabel("\(spot.isResume ? "Resume" : "Play") \(playable.episodeName). \(detail).")
                    .listRowBackground(Theme.gold)
                }
            }
        }
    }

    /// "More like this" (2.4): AD-confirmed
    /// recommendations from the bridge, tappable
    /// straight to their own title pages.
    @ViewBuilder
    private var moreLikeThisSection: some View {
        if !recommendations.isEmpty {
            Section("More like this") {
                ForEach(recommendations) { item in
                    NavigationLink(value: item.ref) {
                        // Poster thumb with the AD badge
                        // (2.7): these picks are AD-confirmed.
                        // Decoration only; label unchanged.
                        HStack(alignment: .top, spacing: 12) {
                            PosterImage(path: item.posterPath, title: item.title,
                                        width: 46, badge: true, placeholderText: .initials)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.headline)
                                Text(recommendationLine(item))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityLabel("\(item.title). \(recommendationLine(item)).")
                }
            }
        }
    }

    private func recommendationLine(_ item: RecommendationItem) -> String {
        var parts: [String] = []
        if let year = item.year { parts.append(String(year)) }
        parts.append(item.type == "tv" ? "Show" : "Movie")
        if !item.services.isEmpty {
            parts.append("Audio description on " + item.services.joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    /// Splits the bridge's version list into seasons,
    /// keeping the bridge's order within and across
    /// groups. Falls back to one unlabelled group when no
    /// label names a season.
    private func vaultGroups(_ versions: [VaultVersion]) -> [VaultGroup] {
        guard versions.contains(where: { vaultSeason(of: $0.label) != nil }) else {
            return [VaultGroup(season: nil, versions: versions)]
        }
        var groups: [VaultGroup] = []
        for version in versions {
            let season = vaultSeason(of: version.label)
            if let index = groups.firstIndex(where: { $0.season == season }) {
                groups[index].versions.append(version)
            } else {
                groups.append(VaultGroup(season: season, versions: [version]))
            }
        }
        return groups
    }

    /// "Season 4 (2021) US" → 4; anything else → nil.
    private func vaultSeason(of label: String) -> Int? {
        guard label.hasPrefix("Season ") else { return nil }
        let digits = label.dropFirst("Season ".count).prefix { $0.isNumber }
        return Int(digits)
    }

    /// One Audio Vault version row: the version label plus
    /// a Download cue. At accessibility text sizes the cue
    /// drops below the label instead of squeezing beside it.
    @ViewBuilder
    private func vaultRowLabel(_ version: VaultVersion) -> some View {
        if dynamicTypeSize >= .accessibility1 {
            VStack(alignment: .leading, spacing: 2) {
                Text(version.label)
                downloadCue
            }
        } else {
            HStack {
                Text(version.label)
                Spacer()
                downloadCue
            }
        }
    }

    /// The cue that a Vault row is tappable: "Download" in
    /// the accent tint plus a trailing chevron.
    private var downloadCue: some View {
        HStack(spacing: 4) {
            Text("Download")
                .foregroundStyle(Color.accentColor)
            Image(systemName: "chevron.right")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// Each season row drills into its episode list, and
    /// says how far through the season he is.
    private func seasonRow(_ season: Int) -> some View {
        let entry = watchedEntry
        let progress = entry?.progress(for: season)
        let isWatched = progress?.isWatched ?? false
        let count = entry.flatMap { store.knownEpisodeCount($0, season: season) }
        let watchedCount = progress?.watchedEpisodes.count ?? 0
        let stateText: String
        if isWatched {
            stateText = "Watched"
        } else if watchedCount > 0, let count = count {
            stateText = "\(watchedCount) of \(count) episodes"
        } else if watchedCount > 0 {
            stateText = "\(watchedCount) episodes watched"
        } else {
            stateText = "Not watched"
        }
        let name = season == 0 ? "Specials" : "Season \(season)"
        return NavigationLink(value: SeasonRoute(ref: ref, season: season)) {
            if dynamicTypeSize >= .accessibility1 {
                // At accessibility text sizes the state drops
                // below the season name instead of squeezing
                // beside it.
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .foregroundStyle(.primary)
                    HStack(spacing: 6) {
                        if isWatched {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(Color.watchedGreen)
                        }
                        Text(stateText)
                            .foregroundStyle(.primary)
                    }
                }
            } else {
                HStack {
                    Text(name)
                        .foregroundStyle(.primary)
                    Spacer()
                    if isWatched {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.watchedGreen)
                    }
                    Text(stateText)
                        .foregroundStyle(.primary)
                }
            }
        }
        .accessibilityLabel("\(name), \(stateText.lowercased())")
        .accessibilityHint("Double tap to open the episode list for \(season == 0 ? "the specials" : "season \(season)")")
    }

    /// The summary to show: the title response's overview
    /// wins; the search result's is the fallback.
    private var aboutOverview: String? {
        if let overview = verdict?.overview, !overview.isEmpty { return overview }
        if let overview = ref.overview, !overview.isEmpty { return overview }
        return nil
    }

    /// The About row's text, updating in place as the
    /// verdict lands (F1).
    private var aboutText: String {
        if let overview = aboutOverview { return overview }
        return isLoading ? "Checking…" : "No summary available for this title."
    }

    private var headerLine: String {
        if let year = ref.year { return "\(ref.typeLabel), \(year)" }
        return ref.typeLabel
    }

    /// The heading's spoken form, including the load state
    /// folded into it (2.1).
    private var headingLabel: String {
        var label = "\(ref.title), \(headerLine)."
        if isLoading {
            label += " Checking audio description sources."
        } else if loadFailed {
            label += verdict == nil
                ? " Couldn't reach the bridge just now."
                : " Showing last known answers — the bridge couldn't be reached just now."
        }
        return label
    }

    /// Land VoiceOver focus on the heading, after a short
    /// settle delay. Called when the page appears, and
    /// again whenever the page's content restructures
    /// under it (2.1).
    /// The single focus claim for this page (2.6): land
    /// on the heading and tell VoiceOver the screen
    /// changed, so it starts reading here instead of on
    /// the covered list.
    private func claimFocusOnHeading() {
        focus = .heading
        Announce.screenChanged(headingLabel)
    }

    /// Re-land the heading claim while the page is still
    /// settling (2.7.2): the first three seconds after
    /// it opens. Past that window he is already swiping,
    /// and a claim would yank him back to the top.
    private func reclaimFocusIfSettling() {
        guard Date().timeIntervalSince(appearedAt) < 3 else { return }
        claimFocusOnHeading()
    }

    private var adpText: String {
        guard let adp = verdict?.adp else {
            return isLoading ? "Checking…" : "Couldn't check the AD listings"
        }
        switch adp.status {
        case "found":
            return adp.services.isEmpty
                ? "Audio description available"
                : "Audio description on: \(adp.services.joined(separator: ", "))"
        case "none":
            return "No AD services found"
        default:
            return "Couldn't check the AD listings"
        }
    }

    private var vaultText: String {
        guard let vault = verdict?.vault else {
            return isLoading ? "Checking…" : "Couldn't check Audio Vault"
        }
        switch vault.status {
        case "found": return "On Audio Vault"
        case "none": return "Not on Audio Vault"
        default: return "Couldn't check Audio Vault"
        }
    }

    private var stremioText: String {
        guard let stremio = verdict?.stremio else {
            return isLoading ? "Checking…" : "Couldn't check your Stremio"
        }
        if let name = stremio.foundName { return "Your Stremio: \(name)" }
        switch stremio.status {
        case "none": return "No AD-tagged stream found"
        case "found": return "No AD-tagged stream found"
        default: return "Couldn't check your Stremio"
        }
    }

    private func dateText(_ date: Date?) -> String {
        guard let date = date else { return "an unknown date" }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: date)
    }

    /// Reloads the verdict; returns true when it changed
    /// (the page restructured — the caller re-lands focus).
    private func reload() async -> Bool {
        isLoading = true
        let hadVerdict = verdict != nil
        do {
            let fresh = try await store.client.title(tmdbId: ref.tmdbId, type: ref.type, region: store.region)
            let changed = fresh != verdict
            verdict = fresh
            loadFailed = false
            store.noteVerdict(fresh)
            if changed {
                // The verdict arrived (or changed): say so.
                // Focus is re-landed by the caller (2.1) —
                // the announcement alone left VoiceOver
                // stranded whenever the section rebuild
                // knocked it off the page.
                Announce.post(adpText)
            }
            isLoading = false
            return changed
        } catch {
            loadFailed = true
            if !hadVerdict {
                Announce.post("Couldn't reach the bridge just now.")
            }
        }
        isLoading = false
        return false
    }
}
