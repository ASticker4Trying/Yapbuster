import Foundation

/// How a newly-described fetch ended: fresh lists, the
/// bridge doesn't have the endpoint yet (404), or the
/// bridge couldn't be reached at all.
enum NewlyFetchOutcome {
    case success
    case notAvailable
    case failed
}

/// All of Yapbuster's state in one Codable JSON snapshot in
/// Documents, following the same pattern as Dot Coach:
/// tolerant decoding, atomic writes, one file (adscout.json).
final class ScoutStore: ObservableObject {
    @Published var watchlist: [WatchEntry] = []
    @Published var watched: [WatchedEntry] = []
    @Published var hits: [Hit] = []
    /// Episode lists fetched from the bridge, keyed
    /// "\(tmdbId)-\(season)", so Watched and Home can work
    /// offline and episode names are on hand.
    @Published var seasonCache: [String: SeasonResponse] = [:]
    /// Last good popular-with-AD response, so the Popular
    /// screen opens instantly while a fresh one loads.
    @Published var popularCache: PopularResponse?
    /// Last good newly-described response, cached the
    /// same way as the popular lists.
    @Published var newlyCache: PopularResponse?
    @Published var bridgeURL: String = ScoutStore.defaultBridgeURL
    @Published var bridgeKey: String = ScoutStore.defaultBridgeKey
    @Published var backgroundChecks: Bool = ScoutStore.defaultBackgroundChecks
    /// Set once the first background run has stored its
    /// baseline, so it never notifies about old news.
    @Published var backgroundBaselineDone: Bool = false
    /// One-time 1.6 migration flags, carried in the
    /// snapshot: whether the build's background-check
    /// default has been applied (so a later manual change
    /// in Settings sticks), and whether the seed titles
    /// have been resolved onto the watchlist.
    var backgroundChecksDefaulted: Bool = false
    var seededTitlesDone: Bool = false
    /// 1.7: the streaming services the user has (canonical
    /// names from ServiceCatalog), used to rank the title
    /// page's best-way-to-watch list. Empty = no ranking,
    /// behavior exactly as before.
    @Published var myServices: [String] = []
    /// 1.7: the region for the TMDB watch-providers
    /// lookup, a two-letter country code.
    @Published var region: String = "US"
    /// The offline verdict history (1.7; full history
    /// in 1.8): every verdict fetched, newest first, one
    /// entry per title, capped at 500.
    @Published var recentlyViewed: [RecentEntry] = []
    /// The last searches he ran (2.1), newest first, so a
    /// title can be re-checked without retyping.
    @Published var recentSearches: [String] = []
    /// Playback positions for vault episodes (2.2), keyed
    /// "local:<itemId>:<file>" or "pc:<itemId>:<epId>".
    @Published var vaultPositions: [String: Double] = [:]
    /// Known durations for vault episodes (2.2), same keys
    /// as vaultPositions; learned while playing.
    @Published var vaultDurations: [String: Double] = [:]
    /// Vault items downloaded onto the phone itself (2.2).
    @Published var vaultLocal: [VaultLocalItem] = []
    /// Playback speed remembered per show (2.4), keyed
    /// "movie-<tmdbId>" / "tv-<tmdbId>".
    @Published var vaultRates: [String: Double] = [:]
    /// Playback defaults (2.5): the speed a title with
    /// no remembered speed starts at, the remote/skip
    /// interval in seconds, and the binge countdown
    /// length (0 = advance immediately).
    @Published var defaultRate: Double = 1.0
    @Published var skipSeconds: Int = 30
    @Published var countdownSeconds: Int = 5
    /// The player's last queue (2.5), restored paused
    /// on relaunch. Nil = nothing to restore.
    @Published var vaultSession: VaultSession?
    /// Set when load() had to fall back to the rolling
    /// backup (2.5) — surfaced once on Home.
    @Published var didRecoverFromBackup = false

    @Published var isChecking: Bool = false
    /// In-memory only: the launch check runs once per opening.
    var didLaunchCheck = false
    /// In-memory only: a search typed on Home, handed to the
    /// Search tab, which runs it and clears this back to nil.
    @Published var pendingSearch: String?
    /// In-memory only: the id of the title whose detail
    /// page was opened most recently. Lists use it to put
    /// VoiceOver focus back on that title's row when he
    /// pops back (1.9).
    var lastOpenedTitleID: String?

    static let defaultBridgeURL = ""
    static let defaultBridgeKey = ""
    /// Whether background watchlist checks start out on.
    /// Default off: the user turns them on in Settings.
    static let defaultBackgroundChecks = false
    /// Titles seeded onto the watchlist by name on first
    /// launch, resolved through the normal search flow —
    /// no hardcoded ids, so a seed can never point at the
    /// wrong title. Yapbuster seeds nothing.
    static let seedTitles: [String] = []

    var client: BridgeClient {
        BridgeClient(baseURLString: bridgeURL, key: bridgeKey)
    }

    // MARK: - Snapshot

    private struct Snapshot: Codable {
        var watchlist: [WatchEntry] = []
        var watched: [WatchedEntry] = []
        var hits: [Hit] = []
        var seasonCache: [String: SeasonResponse] = [:]
        var popular: PopularResponse?
        var newly: PopularResponse?
        var bridgeURL: String = ScoutStore.defaultBridgeURL
        var bridgeKey: String = ScoutStore.defaultBridgeKey
        var backgroundChecks: Bool = ScoutStore.defaultBackgroundChecks
        var backgroundBaselineDone: Bool = false
        var backgroundChecksDefaulted: Bool = false
        var seededTitlesDone: Bool = false
        var myServices: [String] = []
        var region: String = "US"
        var recentlyViewed: [RecentEntry] = []
        var recentSearches: [String] = []
        var vaultPositions: [String: Double] = [:]
        var vaultDurations: [String: Double] = [:]
        var vaultRates: [String: Double] = [:]
        var vaultLocal: [VaultLocalItem] = []
        var defaultRate: Double = 1.0
        var skipSeconds: Int = 30
        var countdownSeconds: Int = 5
        var vaultSession: VaultSession?

        enum CodingKeys: String, CodingKey {
            case watchlist, watched, hits, seasonCache, popular, newly, bridgeURL, bridgeKey
            case backgroundChecks, backgroundBaselineDone
            case backgroundChecksDefaulted, seededTitlesDone
            case myServices, region, recentlyViewed, recentSearches, vaultPositions, vaultLocal, vaultDurations, vaultRates
            case defaultRate, skipSeconds, countdownSeconds, vaultSession
        }

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            watchlist = try c.decodeIfPresent([WatchEntry].self, forKey: .watchlist) ?? []
            watched = try c.decodeIfPresent([WatchedEntry].self, forKey: .watched) ?? []
            hits = try c.decodeIfPresent([Hit].self, forKey: .hits) ?? []
            seasonCache = try c.decodeIfPresent([String: SeasonResponse].self, forKey: .seasonCache) ?? [:]
            popular = try c.decodeIfPresent(PopularResponse.self, forKey: .popular)
            newly = try c.decodeIfPresent(PopularResponse.self, forKey: .newly)
            bridgeURL = try c.decodeIfPresent(String.self, forKey: .bridgeURL) ?? ScoutStore.defaultBridgeURL
            bridgeKey = try c.decodeIfPresent(String.self, forKey: .bridgeKey) ?? ScoutStore.defaultBridgeKey
            backgroundChecks = try c.decodeIfPresent(Bool.self, forKey: .backgroundChecks) ?? ScoutStore.defaultBackgroundChecks
            backgroundBaselineDone = try c.decodeIfPresent(Bool.self, forKey: .backgroundBaselineDone) ?? false
            backgroundChecksDefaulted = try c.decodeIfPresent(Bool.self, forKey: .backgroundChecksDefaulted) ?? false
            seededTitlesDone = try c.decodeIfPresent(Bool.self, forKey: .seededTitlesDone) ?? false
            myServices = try c.decodeIfPresent([String].self, forKey: .myServices) ?? []
            region = try c.decodeIfPresent(String.self, forKey: .region) ?? "US"
            recentlyViewed = try c.decodeIfPresent([RecentEntry].self, forKey: .recentlyViewed) ?? []
            recentSearches = try c.decodeIfPresent([String].self, forKey: .recentSearches) ?? []
            vaultPositions = try c.decodeIfPresent([String: Double].self, forKey: .vaultPositions) ?? [:]
            vaultDurations = try c.decodeIfPresent([String: Double].self, forKey: .vaultDurations) ?? [:]
            vaultRates = try c.decodeIfPresent([String: Double].self, forKey: .vaultRates) ?? [:]
            defaultRate = try c.decodeIfPresent(Double.self, forKey: .defaultRate) ?? 1.0
            skipSeconds = try c.decodeIfPresent(Int.self, forKey: .skipSeconds) ?? 30
            countdownSeconds = try c.decodeIfPresent(Int.self, forKey: .countdownSeconds) ?? 5
            vaultSession = try c.decodeIfPresent(VaultSession.self, forKey: .vaultSession)
            vaultLocal = try c.decodeIfPresent([VaultLocalItem].self, forKey: .vaultLocal) ?? []
        }
    }

    private var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("adscout.json")
    }

    /// The rolling backup (2.5): every write first
    /// copies the current file here, so a corrupt main
    /// file costs at most one save's worth of changes.
    private var backupURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("adscout-backup.json")
    }

    init() {
        load()
        // One-time 1.6 default: builds whose default is
        // background checks ON apply that default once —
        // on a fresh install and on the first launch after
        // updating — then never again, so turning them off
        // in Settings sticks.
        if !backgroundChecksDefaulted {
            backgroundChecks = ScoutStore.defaultBackgroundChecks
            backgroundChecksDefaulted = true
            save()
        }
    }

    func load() {
        var snap = (try? Data(contentsOf: fileURL))
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
        if snap == nil {
            // Main file unreadable — fall back to the
            // rolling backup instead of starting empty
            // (2.5).
            snap = (try? Data(contentsOf: backupURL))
                .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) }
            if snap != nil { didRecoverFromBackup = true }
        }
        guard let snap else { return }
        applySnapshot(snap)
    }

    private func applySnapshot(_ snap: Snapshot) {
        watchlist = snap.watchlist
        watched = snap.watched
        hits = snap.hits
        seasonCache = snap.seasonCache
        popularCache = snap.popular
        newlyCache = snap.newly
        bridgeURL = snap.bridgeURL
        bridgeKey = snap.bridgeKey
        backgroundChecks = snap.backgroundChecks
        backgroundBaselineDone = snap.backgroundBaselineDone
        backgroundChecksDefaulted = snap.backgroundChecksDefaulted
        seededTitlesDone = snap.seededTitlesDone
        myServices = snap.myServices
        region = snap.region
        recentlyViewed = snap.recentlyViewed
        recentSearches = snap.recentSearches
        vaultPositions = snap.vaultPositions
        vaultRates = snap.vaultRates
        vaultDurations = snap.vaultDurations
        vaultLocal = snap.vaultLocal
        defaultRate = snap.defaultRate
        skipSeconds = snap.skipSeconds
        countdownSeconds = snap.countdownSeconds
        vaultSession = snap.vaultSession
    }

    // MARK: - Data safety (2.5)

    /// Import a previously exported adscout.json:
    /// replaces all lists and settings with the file's.
    /// Returns false when the file isn't one of ours.
    func importData(_ data: Data) -> Bool {
        guard let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return false }
        applySnapshot(snap)
        save()
        return true
    }

    /// The data file itself, for the Settings share
    /// link. Settings flushes pending saves when it
    /// appears, so the shared copy is current.
    var dataFileURL: URL { fileURL }

    /// Drop saved positions/durations for episodes that
    /// no longer exist (deleted, or gone from the PC
    /// library), so the store file doesn't grow forever.
    func pruneVaultPositions(validKeys: Set<String>) {
        let p = vaultPositions.filter { validKeys.contains($0.key) }
        let d = vaultDurations.filter { validKeys.contains($0.key) }
        if p.count != vaultPositions.count || d.count != vaultDurations.count {
            vaultPositions = p
            vaultDurations = d
            save()
        }
    }

    func setVaultSession(_ session: VaultSession?) {
        vaultSession = session
        save()
    }

    // MARK: - Saving (coalesced, 1.9)

    /// Mutations are frequent and small — an episode tick,
    /// a hit clearing when a title page opens — while the
    /// snapshot is the whole state and only grows: up to
    /// 500 history verdicts (a show's verdict runs to
    /// several KB with its Audio Vault version list), the
    /// watchlist's own verdict copies, and every cached
    /// episode list. Encoding and atomically rewriting the
    /// whole file on the caller's thread for each small
    /// change cost more than the change itself, so saves
    /// are coalesced: save() captures the state and
    /// schedules a single encode-and-write on a serial
    /// background queue a moment later, and a burst of
    /// saves lands as one write of the latest state.
    /// flushPendingSave() writes immediately — the
    /// background-check handler calls it before completing
    /// its task, and the app calls it when the scene moves
    /// to the background, so no write ever waits on the
    /// timer when the process may be suspended or killed.
    private let saveQueue = DispatchQueue(label: "com.yapbuster.app.snapshot-save")
    /// Guarded by saveQueue.
    private var pendingSnapshot: Snapshot?
    /// Guarded by saveQueue.
    private var pendingSaveWork: DispatchWorkItem?

    private func makeSnapshot() -> Snapshot {
        var snap = Snapshot()
        snap.watchlist = watchlist
        snap.watched = watched
        snap.hits = hits
        snap.seasonCache = seasonCache
        snap.popular = popularCache
        snap.newly = newlyCache
        snap.bridgeURL = bridgeURL
        snap.bridgeKey = bridgeKey
        snap.backgroundChecks = backgroundChecks
        snap.backgroundBaselineDone = backgroundBaselineDone
        snap.backgroundChecksDefaulted = backgroundChecksDefaulted
        snap.seededTitlesDone = seededTitlesDone
        snap.myServices = myServices
        snap.region = region
        snap.recentlyViewed = recentlyViewed
        snap.recentSearches = recentSearches
        snap.vaultPositions = vaultPositions
        snap.vaultDurations = vaultDurations
        snap.vaultLocal = vaultLocal
        snap.vaultRates = vaultRates
        snap.defaultRate = defaultRate
        snap.skipSeconds = skipSeconds
        snap.countdownSeconds = countdownSeconds
        snap.vaultSession = vaultSession
        return snap
    }

    func save() {
        let snap = makeSnapshot()
        saveQueue.async { [weak self] in
            guard let self else { return }
            self.pendingSnapshot = snap
            self.pendingSaveWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let pending = self.pendingSnapshot else { return }
                self.pendingSnapshot = nil
                self.pendingSaveWork = nil
                self.writeSnapshot(pending)
            }
            self.pendingSaveWork = work
            self.saveQueue.asyncAfter(deadline: .now() + 0.75, execute: work)
        }
    }

    /// Writes any pending save right now, capturing the
    /// current state first. Call before the process may go
    /// away: background-task completion, scene backgrounding.
    func flushPendingSave() {
        save()
        saveQueue.sync {
            pendingSaveWork?.cancel()
            pendingSaveWork = nil
            if let pending = pendingSnapshot {
                pendingSnapshot = nil
                writeSnapshot(pending)
            }
        }
    }

    private func writeSnapshot(_ snap: Snapshot) {
        if let data = try? JSONEncoder().encode(snap) {
            // Keep the previous good file as the backup
            // before replacing it (2.5).
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try? FileManager.default.removeItem(at: backupURL)
                try? FileManager.default.copyItem(at: fileURL, to: backupURL)
            }
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    // MARK: - Lookups

    func watchEntry(tmdbId: Int, type: String) -> WatchEntry? {
        watchlist.first { $0.tmdbId == tmdbId && $0.type == type }
    }

    func watchedEntry(tmdbId: Int, type: String) -> WatchedEntry? {
        watched.first { $0.tmdbId == tmdbId && $0.type == type }
    }

    /// Best verdict we already hold for a title, if any —
    /// used so the detail screen can show last-known answers
    /// when the bridge can't be reached. The watchlist copy
    /// wins; the recently-viewed history (1.7) is the
    /// fallback, so any title he has checked before opens
    /// with its last known answers.
    func cachedVerdict(tmdbId: Int, type: String) -> TitleVerdict? {
        if let verdict = watchEntry(tmdbId: tmdbId, type: type)?.verdict {
            return verdict
        }
        return recentlyViewed.first { $0.tmdbId == tmdbId && $0.type == type }?.verdict
    }

    // MARK: - My services & region (1.7)

    func hasService(_ service: String) -> Bool {
        myServices.contains(service)
    }

    func setService(_ service: String, on: Bool) {
        if on {
            if !myServices.contains(service) { myServices.append(service) }
        } else {
            myServices.removeAll { $0 == service }
        }
        save()
    }

    // MARK: - Watchlist

    func addToWatchlist(_ verdict: TitleVerdict) {
        guard watchEntry(tmdbId: verdict.tmdbId, type: verdict.type) == nil else { return }
        watchlist.append(WatchEntry(
            tmdbId: verdict.tmdbId, type: verdict.type,
            title: verdict.title, year: verdict.year,
            lastChecked: Date(), verdict: verdict
        ))
        save()
    }

    func removeFromWatchlist(tmdbId: Int, type: String) {
        watchlist.removeAll { $0.tmdbId == tmdbId && $0.type == type }
        save()
    }

    /// Removes by the entry's stable id — used by swipe
    /// delete, which captures the ids before mutating
    /// instead of reading indices out of a mutating array.
    func removeFromWatchlist(id: String) {
        watchlist.removeAll { $0.id == id }
        save()
    }

    /// Records a verdict he has just seen on the detail
    /// screen: refreshes the stored copy and clears any
    /// pending hits for that title.
    func noteVerdict(_ verdict: TitleVerdict) {
        if let index = watchlist.firstIndex(where: { $0.tmdbId == verdict.tmdbId && $0.type == verdict.type }) {
            watchlist[index].verdict = verdict
            watchlist[index].lastChecked = Date()
            watchlist[index].title = verdict.title
            watchlist[index].year = verdict.year
        }
        if let index = watched.firstIndex(where: { $0.tmdbId == verdict.tmdbId && $0.type == verdict.type }),
           let seasons = verdict.seasons {
            watched[index].totalSeasons = seasons
            // He has seen the current season count on the
            // title page, so it is no longer news (1.7).
            watched[index].lastKnownSeasonCount = seasons
        }
        recordRecent(verdict)
        hits.removeAll { $0.tmdbId == verdict.tmdbId && $0.type == verdict.type }
        save()
    }

    /// Adds a fetched verdict to the offline history:
    /// newest first, one entry per title. 1.7 kept the
    /// last 20; 1.8 keeps the full history, capped at
    /// 500 so the snapshot file stays a sane size.
    /// Remember a search he ran (2.1): newest first,
    /// de-duplicated case-insensitively, capped at 10.
    func noteSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        recentSearches.removeAll { $0.lowercased() == trimmed.lowercased() }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > 10 {
            recentSearches = Array(recentSearches.prefix(10))
        }
        save()
    }

    func clearRecentSearches() {
        recentSearches = []
        save()
    }

    // MARK: - Vault downloads on this phone (2.2)

    /// Application Support/VaultDownloads — survives cache
    /// purges, excluded from nothing in particular; items
    /// are deleted only from the Downloads screen.
    static func vaultDownloadsDir() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("VaultDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func vaultLocalFileURL(item: VaultLocalItem, episode: VaultLocalEpisode) -> URL {
        ScoutStore.vaultDownloadsDir()
            .appendingPathComponent(item.id, isDirectory: true)
            .appendingPathComponent(episode.file)
    }

    func addVaultLocalItem(_ item: VaultLocalItem) {
        vaultLocal.removeAll { $0.id == item.id }
        vaultLocal.insert(item, at: 0)
        save()
    }

    func removeVaultLocalItem(_ item: VaultLocalItem) {
        vaultLocal.removeAll { $0.id == item.id }
        let dir = ScoutStore.vaultDownloadsDir().appendingPathComponent(item.id, isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        vaultPositions = vaultPositions.filter { !$0.key.hasPrefix("local:\(item.id):") }
        save()
    }

    /// Remove one episode of a local item (2.2): the file
    /// goes, its saved position goes, and an item left
    /// with no episodes removes itself.
    func removeVaultLocalEpisode(item: VaultLocalItem, episode: VaultLocalEpisode) {
        guard let ix = vaultLocal.firstIndex(where: { $0.id == item.id }) else { return }
        var updated = vaultLocal[ix]
        let fileURL = vaultLocalFileURL(item: item, episode: episode)
        try? FileManager.default.removeItem(at: fileURL)
        updated.episodes.removeAll { $0.id == episode.id }
        vaultPositions.removeValue(forKey: "local:\(item.id):\(episode.file)")
        vaultDurations.removeValue(forKey: "local:\(item.id):\(episode.file)")
        if updated.episodes.isEmpty {
            vaultLocal.remove(at: ix)
            let dir = ScoutStore.vaultDownloadsDir().appendingPathComponent(item.id, isDirectory: true)
            try? FileManager.default.removeItem(at: dir)
        } else {
            vaultLocal[ix] = updated
        }
        save()
    }

    func vaultPosition(forKey key: String) -> Double {
        vaultPositions[key] ?? 0
    }

    /// Per-show playback speed (2.4).
    func vaultRate(forKey key: String) -> Float? {
        guard let value = vaultRates[key] else { return nil }
        return Float(value)
    }

    func setVaultRate(_ rate: Float, forKey key: String) {
        vaultRates[key] = Double(rate)
        save()
    }

    func setVaultPosition(_ seconds: Double, forKey key: String) {
        vaultPositions[key] = seconds
        save()
    }

    func setVaultDuration(_ seconds: Double, forKey key: String) {
        guard seconds > 0, abs((vaultDurations[key] ?? 0) - seconds) > 1 else { return }
        vaultDurations[key] = seconds
        save()
    }

    /// Short progress words for an episode row: "Finished",
    /// "12 of 45 minutes played", "Started", or "" when
    /// nothing is known yet.
    func vaultProgressText(forKey key: String) -> String {
        let pos = vaultPositions[key] ?? 0
        let dur = vaultDurations[key] ?? 0
        guard pos > 0 else { return "" }
        if dur > 0 {
            if pos >= dur - 5 { return "Finished" }
            return "\(Int(pos / 60)) of \(Int(dur / 60)) minutes played"
        }
        return "Started, \(Int(pos / 60)) minutes in"
    }

    /// "12 minutes left" for an episode row (2.6) —
    /// empty unless the episode is part-way through and
    /// its length is known.
    func vaultTimeLeftText(forKey key: String) -> String {
        let pos = vaultPositions[key] ?? 0
        let dur = vaultDurations[key] ?? 0
        guard pos > 0, dur > 0, pos < dur - 5 else { return "" }
        let left = max(1, Int((dur - pos) / 60))
        return "\(left) minute\(left == 1 ? "" : "s") left"
    }

    private func recordRecent(_ verdict: TitleVerdict) {
        recentlyViewed.removeAll { $0.tmdbId == verdict.tmdbId && $0.type == verdict.type }
        recentlyViewed.insert(RecentEntry(
            tmdbId: verdict.tmdbId, type: verdict.type,
            title: verdict.title, year: verdict.year,
            verdict: verdict, lastChecked: Date()
        ), at: 0)
        if recentlyViewed.count > 500 {
            recentlyViewed = Array(recentlyViewed.prefix(500))
        }
    }

    func clearHits(tmdbId: Int, type: String) {
        hits.removeAll { $0.tmdbId == tmdbId && $0.type == type }
        save()
    }

    /// One-time seed (1.6): resolves each name in
    /// `seedTitles` through the normal search flow and
    /// puts the best match on the watchlist, so a title
    /// the user asked to be watched is watched from the
    /// first launch after the update. An exact title match wins;
    /// otherwise the top result. Marked done only when
    /// every search actually reached the bridge — if the
    /// bridge is down, it retries on the next launch
    /// instead of silently never seeding.
    func seedWatchlistIfNeeded() async {
        guard !seededTitlesDone else { return }
        guard !ScoutStore.seedTitles.isEmpty else {
            seededTitlesDone = true
            save()
            return
        }
        var allResolved = true
        for name in ScoutStore.seedTitles {
            do {
                let results = try await client.search(query: name).results
                guard let match = results.first(where: {
                    $0.title.caseInsensitiveCompare(name) == .orderedSame
                }) ?? results.first else { continue }
                guard watchEntry(tmdbId: match.tmdbId, type: match.type) == nil else { continue }
                let verdict = (try? await client.title(tmdbId: match.tmdbId, type: match.type))
                    ?? TitleVerdict(tmdbId: match.tmdbId, type: match.type,
                                    title: match.title, year: match.year, seasons: nil)
                addToWatchlist(verdict)
            } catch {
                allResolved = false
            }
        }
        if allResolved {
            seededTitlesDone = true
            save()
        }
    }

    // MARK: - Watched

    /// Movies: toggles the watched mark. Returns true if the
    /// movie is now watched. Marking watched also takes the
    /// title off the watchlist.
    @discardableResult
    func toggleWatchedMovie(_ verdict: TitleVerdict) -> Bool {
        if watchedEntry(tmdbId: verdict.tmdbId, type: verdict.type) != nil {
            watched.removeAll { $0.tmdbId == verdict.tmdbId && $0.type == verdict.type }
            save()
            return false
        }
        watched.append(WatchedEntry(
            tmdbId: verdict.tmdbId, type: verdict.type,
            title: verdict.title, year: verdict.year,
            watchedDate: Date(), seasonProgress: [], totalSeasons: nil
        ))
        removeFromWatchlist(tmdbId: verdict.tmdbId, type: verdict.type)
        save()
        return true
    }

    // MARK: - Show progress (seasons & episodes)

    /// Finds the watched entry for a show, creating it if
    /// needed, and returns its index. Also refreshes the
    /// entry's title/year/total-seasons from the verdict.
    private func upsertShowEntry(_ verdict: TitleVerdict) -> Int {
        if let index = watched.firstIndex(where: { $0.tmdbId == verdict.tmdbId && $0.type == verdict.type }) {
            watched[index].title = verdict.title
            watched[index].year = verdict.year
            if let seasons = verdict.seasons { watched[index].totalSeasons = seasons }
            return index
        }
        watched.append(WatchedEntry(
            tmdbId: verdict.tmdbId, type: verdict.type,
            title: verdict.title, year: verdict.year,
            watchedDate: nil, seasonProgress: [],
            totalSeasons: verdict.seasons
        ))
        return watched.count - 1
    }

    /// Drops a show's entry once nothing in it is watched
    /// any more.
    private func cleanupShowEntry(tmdbId: Int, type: String) {
        guard let index = watched.firstIndex(where: { $0.tmdbId == tmdbId && $0.type == type }),
              watched[index].type == "tv",
              !watched[index].hasAnyProgress else { return }
        watched.remove(at: index)
    }

    /// Applies a change to one season's progress inside the
    /// entry at `index`, creating the progress if needed.
    private func updateProgress(entryIndex: Int, season: Int,
                                _ change: (inout SeasonProgress) -> Void) {
        if let pIndex = watched[entryIndex].seasonProgress.firstIndex(where: { $0.season == season }) {
            change(&watched[entryIndex].seasonProgress[pIndex])
        } else {
            var progress = SeasonProgress(season: season)
            change(&progress)
            watched[entryIndex].seasonProgress.append(progress)
        }
    }

    /// Marks a whole season watched, or undoes that mark.
    /// Marking takes the title off the watchlist.
    func setSeasonComplete(_ verdict: TitleVerdict, season: Int, complete: Bool) {
        let index = upsertShowEntry(verdict)
        updateProgress(entryIndex: index, season: season) { progress in
            progress.markedComplete = complete
            if complete, let count = cachedSeason(tmdbId: verdict.tmdbId, season: season)?.episodes.count,
               progress.episodeCount == nil {
                progress.episodeCount = count
            }
        }
        if complete {
            removeFromWatchlist(tmdbId: verdict.tmdbId, type: verdict.type)
        } else {
            cleanupShowEntry(tmdbId: verdict.tmdbId, type: verdict.type)
        }
        save()
    }

    /// Toggles one episode. If the season was marked
    /// complete as a whole, un-ticking an episode first
    /// expands the mark into the individual episodes.
    func toggleEpisode(_ verdict: TitleVerdict, season: Int, episode: Int, episodeCount: Int?) {
        let index = upsertShowEntry(verdict)
        var turnedOn = false
        updateProgress(entryIndex: index, season: season) { progress in
            if let count = episodeCount { progress.episodeCount = count }
            if progress.markedComplete {
                let known = progress.episodeCount
                    ?? cachedSeason(tmdbId: verdict.tmdbId, season: season)?.episodes.count
                if let known = known, known > 0 {
                    progress.watchedEpisodes = Set(1...known)
                } else if let cached = cachedSeason(tmdbId: verdict.tmdbId, season: season) {
                    progress.watchedEpisodes = Set(cached.episodes.map { $0.episode })
                }
                progress.markedComplete = false
            }
            if progress.watchedEpisodes.contains(episode) {
                progress.watchedEpisodes.remove(episode)
            } else {
                progress.watchedEpisodes.insert(episode)
                turnedOn = true
            }
        }
        if turnedOn {
            removeFromWatchlist(tmdbId: verdict.tmdbId, type: verdict.type)
        } else {
            cleanupShowEntry(tmdbId: verdict.tmdbId, type: verdict.type)
        }
        save()
    }

    // MARK: - Vault watched sync (2.3)

    /// The one watched state, written from the player:
    /// finishing an episode (or skipping to the next)
    /// ticks it here, in the same season progress the
    /// checklist reads — so the season page, the Watched
    /// tab, and the Library all agree. Marking takes the
    /// title off the watchlist, exactly like ticking the
    /// episode by hand.
    func setVaultEpisodeWatched(tmdbId: Int, type: String, title: String,
                                season: Int, episode: Int, episodeCount: Int?,
                                watched newValue: Bool) {
        if newValue {
            // Build the stub verdict from the existing
            // entry when there is one: upsertShowEntry
            // overwrites title/year from the verdict, and
            // the vault doesn't know the year.
            let existing = watchedEntry(tmdbId: tmdbId, type: type)
            let verdict = TitleVerdict(
                tmdbId: tmdbId, type: type,
                title: existing?.title ?? title,
                year: existing?.year, seasons: nil)
            let index = upsertShowEntry(verdict)
            updateProgress(entryIndex: index, season: season) { progress in
                if let count = episodeCount { progress.episodeCount = count }
                progress.watchedEpisodes.insert(episode)
            }
            removeFromWatchlist(tmdbId: tmdbId, type: type)
        } else {
            guard let index = watched.firstIndex(where: { $0.tmdbId == tmdbId && $0.type == type }) else { return }
            updateProgress(entryIndex: index, season: season) { progress in
                if progress.markedComplete {
                    // Expand the whole-season mark into
                    // individual episodes first, the same
                    // way toggleEpisode does.
                    let known = progress.episodeCount
                        ?? cachedSeason(tmdbId: tmdbId, season: season)?.episodes.count
                    if let known = known, known > 0 {
                        progress.watchedEpisodes = Set(1...known)
                    } else if let cached = cachedSeason(tmdbId: tmdbId, season: season) {
                        progress.watchedEpisodes = Set(cached.episodes.map { $0.episode })
                    }
                    progress.markedComplete = false
                }
                progress.watchedEpisodes.remove(episode)
            }
            cleanupShowEntry(tmdbId: tmdbId, type: type)
        }
        save()
    }

    /// Reads the same shared state for the Library and
    /// title-page rows.
    func isVaultEpisodeWatched(tmdbId: Int, type: String, season: Int, episode: Int) -> Bool {
        guard let entry = watchedEntry(tmdbId: tmdbId, type: type),
              let progress = entry.seasonProgress.first(where: { $0.season == season }) else { return false }
        return progress.isWatched || progress.watchedEpisodes.contains(episode)
    }

    /// A finished vault movie marks the title watched
    /// (the Watched tab's movie path).
    func setVaultMovieWatched(tmdbId: Int, type: String, title: String) {
        guard watchedEntry(tmdbId: tmdbId, type: type) == nil else { return }
        _ = toggleWatchedMovie(TitleVerdict(tmdbId: tmdbId, type: type, title: title, year: nil, seasons: nil))
    }

    func isVaultMovieWatched(tmdbId: Int, type: String) -> Bool {
        watchedEntry(tmdbId: tmdbId, type: type) != nil
    }

    /// Wipes one season's progress entirely.
    func clearSeason(_ verdict: TitleVerdict, season: Int) {
        guard let index = watched.firstIndex(where: { $0.tmdbId == verdict.tmdbId && $0.type == verdict.type }) else { return }
        watched[index].seasonProgress.removeAll { $0.season == season }
        cleanupShowEntry(tmdbId: verdict.tmdbId, type: verdict.type)
        save()
    }

    // MARK: - Season episode cache

    static func seasonCacheKey(tmdbId: Int, season: Int) -> String { "\(tmdbId)-\(season)" }

    func cachedSeason(tmdbId: Int, season: Int) -> SeasonResponse? {
        seasonCache[ScoutStore.seasonCacheKey(tmdbId: tmdbId, season: season)]
    }

    /// Stores a fetched episode list, and teaches the
    /// watched entry that season's episode count.
    func cacheSeason(_ response: SeasonResponse) {
        seasonCache[ScoutStore.seasonCacheKey(tmdbId: response.tmdbId, season: response.season)] = response
        if let index = watched.firstIndex(where: { $0.tmdbId == response.tmdbId && $0.type == "tv" }),
           let pIndex = watched[index].seasonProgress.firstIndex(where: { $0.season == response.season }) {
            watched[index].seasonProgress[pIndex].episodeCount = response.episodes.count
        }
        save()
    }

    /// Episode-count lookup for display: the progress's own
    /// count first, then the cached episode list.
    func knownEpisodeCount(_ entry: WatchedEntry, season: Int) -> Int? {
        if let count = entry.progress(for: season)?.episodeCount { return count }
        return cachedSeason(tmdbId: entry.tmdbId, season: season)?.episodes.count
    }

    // MARK: - Popular with AD

    /// Fetches the popular-with-AD lists and caches the
    /// result for instant display next time. Returns false
    /// when the bridge can't be reached. A successful but
    /// empty response doesn't evict a good cache — the
    /// popular lists never legitimately empty out, so an
    /// empty reply means the bridge had a hiccup.
    @discardableResult
    func refreshPopular() async -> Bool {
        guard let response = try? await client.popular() else { return false }
        // Only swap the cache when the answer actually
        // changed: assigning identical data still rebuilds
        // the Popular list under the user's finger (F5).
        // The no-evict rule stands — an empty response
        // never replaces a good cache.
        if response != popularCache, !response.isEmpty || popularCache == nil {
            popularCache = response
            save()
        }
        return true
    }

    // MARK: - Newly described

    /// Fetches the newly-described lists and caches the
    /// result like the popular lists. A 404 means the
    /// bridge doesn't serve the endpoint yet — a state
    /// the screen reports honestly, distinct from the
    /// bridge being unreachable.
    func refreshNewlyDescribed() async -> NewlyFetchOutcome {
        do {
            let response = try await client.newlyDescribed()
            if response != newlyCache, !response.isEmpty || newlyCache == nil {
                newlyCache = response
                save()
            }
            return .success
        } catch BridgeError.http(404) {
            return .notAvailable
        } catch {
            return .failed
        }
    }

    // MARK: - Continue watching

    /// Shows he has started but not finished, each with its
    /// next unwatched episode, in the order he added them.
    func continueWatching() -> [ContinueItem] {
        var items: [ContinueItem] = []
        for entry in watched where entry.type == "tv" {
            guard entry.hasAnyProgress, !entry.isFullyWatched,
                  let next = nextUnwatchedEpisode(in: entry) else { continue }
            items.append(ContinueItem(ref: entry.ref, season: next.season,
                                      episode: next.episode, episodeName: next.name))
        }
        return items
    }

    private func nextUnwatchedEpisode(in entry: WatchedEntry) -> (season: Int, episode: Int, name: String?)? {
        let highestProgress = entry.seasonProgress.map { $0.season }.max() ?? 0
        let lastSeason = max(entry.totalSeasons ?? 0, highestProgress)
        guard lastSeason > 0 else { return nil }
        for season in 1...lastSeason {
            let progress = entry.progress(for: season)
            if progress?.isWatched == true { continue }
            let watchedSet = progress?.watchedEpisodes ?? []
            if let cached = cachedSeason(tmdbId: entry.tmdbId, season: season), !cached.episodes.isEmpty {
                for episode in cached.sortedEpisodes where !watchedSet.contains(episode.episode) {
                    return (season, episode.episode, episode.name.isEmpty ? nil : episode.name)
                }
                continue // whole cached list watched; look at the next season
            }
            var number = 1
            while watchedSet.contains(number) { number += 1 }
            return (season, number, nil)
        }
        return nil
    }

    func removeWatched(tmdbId: Int, type: String) {
        watched.removeAll { $0.tmdbId == tmdbId && $0.type == type }
        save()
    }

    /// Removes by the entry's stable id — used by swipe
    /// delete, which captures the ids before mutating.
    func removeWatched(id: String) {
        watched.removeAll { $0.id == id }
        save()
    }

    // MARK: - Watchlist checking

    /// Diffs a fresh verdict against the stored one.
    /// A hit is: Audio Vault gained the title (or a new
    /// version of it, or a whole new season on it), the
    /// AD listings gained the title or a service, an
    /// AD-tagged release appeared in his Stremio (1.8),
    /// or a watchlist show gained a season while it has
    /// audio description (1.8). These hits are what the
    /// background check turns into its local notification
    /// — the personal AD alerts.
    static func newHits(old: TitleVerdict?, new: TitleVerdict) -> [Hit] {
        guard let old = old else { return [] } // first look: silent baseline
        var found: [Hit] = []
        let now = Date()
        /// Set when a new-season hit already tells this
        /// pass's season news, so it isn't told twice.
        var seasonNewsTold = false
        if new.vault.status == "found" {
            if old.vault.status != "found" {
                found.append(Hit(tmdbId: new.tmdbId, type: new.type, title: new.title,
                                 reason: "Now on Audio Vault", date: now))
            } else {
                let oldLabels = Set(old.vault.versions.map { $0.label })
                let newLabels = new.vault.versions.map { $0.label }.filter { !oldLabels.contains($0) }
                if !newLabels.isEmpty {
                    // A whole new season on the Vault is
                    // bigger news than a new version of an
                    // old one, and is phrased that way (1.8).
                    let oldSeasons = old.vault.versions.compactMap { vaultSeason(of: $0.label) }
                    let gainedSeasons = newLabels.compactMap { vaultSeason(of: $0) }
                    if let newest = gainedSeasons.max(),
                       let previous = oldSeasons.max(), newest > previous {
                        found.append(Hit(tmdbId: new.tmdbId, type: new.type, title: new.title,
                                         reason: "Season \(newest) now on Audio Vault", date: now))
                        seasonNewsTold = true
                    } else {
                        found.append(Hit(tmdbId: new.tmdbId, type: new.type, title: new.title,
                                         reason: "New version on Audio Vault", date: now))
                    }
                }
            }
        }
        if new.adp.status == "found" {
            let oldServices = Set(old.adp.services)
            let gained = new.adp.services.filter { !oldServices.contains($0) }
            if !gained.isEmpty {
                found.append(Hit(tmdbId: new.tmdbId, type: new.type, title: new.title,
                                 reason: "Audio description added on \(gained.joined(separator: ", "))",
                                 date: now))
            } else if old.adp.status != "found" {
                // The listings gained the title but name
                // no service (rare): still AD news (1.8).
                found.append(Hit(tmdbId: new.tmdbId, type: new.type, title: new.title,
                                 reason: "Audio description now available", date: now))
            }
        }
        if old.stremio.foundName == nil, new.stremio.foundName != nil {
            found.append(Hit(tmdbId: new.tmdbId, type: new.type, title: new.title,
                             reason: "AD-tagged release now in your Stremio", date: now))
        }
        if !seasonNewsTold, new.type == "tv",
           let oldCount = old.seasons, let newCount = new.seasons, newCount > oldCount,
           new.adp.status == "found" || new.vault.status == "found" {
            found.append(Hit(tmdbId: new.tmdbId, type: new.type, title: new.title,
                             reason: "Season \(newCount) of \(new.title) now exists — the show has audio description",
                             date: now))
        }
        return found
    }

    /// "Season 4 (2021) US" → 4; anything else → nil.
    /// The same label shape the title page groups Vault
    /// versions by.
    private static func vaultSeason(of label: String) -> Int? {
        guard label.hasPrefix("Season ") else { return nil }
        let digits = label.dropFirst("Season ".count).prefix { $0.isNumber }
        return Int(digits)
    }

    /// Re-fetches every watchlist title, stores the fresh
    /// verdicts, and records any hits. Also runs the
    /// new-season check over in-progress watched shows
    /// (1.7). Returns the new hits. Used by the launch
    /// check, "Check now", and the background task alike.
    @discardableResult
    func checkWatchlist() async -> [Hit] {
        isChecking = true
        defer { isChecking = false }
        var fresh: [Hit] = []
        let bridge = client
        for index in watchlist.indices {
            let entry = watchlist[index]
            guard let verdict = try? await bridge.title(tmdbId: entry.tmdbId, type: entry.type, region: region) else {
                continue // bridge unreachable: keep last-known, try again next time
            }
            fresh.append(contentsOf: ScoutStore.newHits(old: entry.verdict, new: verdict))
            watchlist[index].verdict = verdict
            watchlist[index].lastChecked = Date()
            watchlist[index].title = verdict.title
            watchlist[index].year = verdict.year
        }
        fresh.append(contentsOf: await checkForNewSeasons(bridge: bridge))
        for hit in fresh where !hits.contains(hit) {
            hits.append(hit)
        }
        save()
        return fresh
    }

    // MARK: - New-season check (1.7)

    /// For each show on the Watched list that is in
    /// progress (started, not fully watched), compares the
    /// bridge's current season count against the stored
    /// one. A season beyond the stored count is news —
    /// exactly once: the stored count is updated in the
    /// same pass, so the same season never alerts twice.
    /// Movies and fully-watched shows are skipped.
    private func checkForNewSeasons(bridge: BridgeClient) async -> [Hit] {
        var fresh: [Hit] = []
        for index in watched.indices {
            let entry = watched[index]
            guard entry.type == "tv", entry.hasAnyProgress, !entry.isFullyWatched else { continue }
            guard let verdict = try? await bridge.title(tmdbId: entry.tmdbId, type: "tv", region: region),
                  let seasons = verdict.seasons else {
                continue // bridge unreachable: keep last-known, try again next time
            }
            let stored = entry.lastKnownSeasonCount ?? entry.totalSeasons
            if let stored = stored, seasons > stored {
                let hit = Hit(
                    tmdbId: entry.tmdbId, type: "tv", title: entry.title,
                    reason: "Season \(seasons) of \(entry.title) now exists — check if it has audio description",
                    date: Date()
                )
                if !hits.contains(hit), !fresh.contains(hit) {
                    fresh.append(hit)
                }
            }
            watched[index].lastKnownSeasonCount = seasons
            watched[index].totalSeasons = seasons
            if let cached = cachedSeason(tmdbId: entry.tmdbId, season: seasons) {
                watched[index].lastKnownLatestEpisodeCount = cached.episodes.count
            }
        }
        return fresh
    }
}
