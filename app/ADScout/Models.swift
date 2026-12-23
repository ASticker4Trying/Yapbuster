import Foundation

// MARK: - Bridge contract models

/// One row from GET /adscout/search.
struct SearchResultItem: Codable, Identifiable, Hashable {
    var tmdbId: Int
    var type: String // "movie" or "tv"
    var title: String
    var year: Int?
    var overview: String?
    /// Artwork (2.7): additive and optional — bridges
    /// that pass TMDB poster/backdrop paths through fill
    /// these in; older bridges omit them and the app
    /// draws designed placeholders instead.
    var posterPath: String? = nil
    var backdropPath: String? = nil

    var id: String { "\(type)-\(tmdbId)" }
    var typeLabel: String { type == "tv" ? "Show" : "Movie" }
    var ref: TitleRef {
        TitleRef(tmdbId: tmdbId, type: type, title: title, year: year, overview: overview,
                 posterPath: posterPath, backdropPath: backdropPath)
    }
}

struct SearchResponse: Codable {
    var results: [SearchResultItem] = []
    /// True while the bridge has deeper pages to pull
    /// (2.1 endless search).
    var more: Bool = false

    enum CodingKeys: String, CodingKey { case results, more }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = try c.decodeIfPresent([SearchResultItem].self, forKey: .results) ?? []
        more = try c.decodeIfPresent(Bool.self, forKey: .more) ?? false
    }
}

/// Lightweight identity passed through navigation.
struct TitleRef: Identifiable, Hashable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    /// Carried from search results so the detail screen can
    /// show a summary even before (or without) a fresh
    /// title fetch. The title response's overview wins.
    var overview: String? = nil
    /// Artwork paths (2.7), carried the same way as the
    /// overview; nil whenever the source didn't have any.
    var posterPath: String? = nil
    var backdropPath: String? = nil

    var id: String { "\(type)-\(tmdbId)" }
    var typeLabel: String { type == "tv" ? "Show" : "Movie" }
}

// MARK: - Verdict (GET /adscout/title)

struct ADPInfo: Codable, Equatable {
    var status: String = "unavailable" // found | none | unavailable
    var services: [String] = []

    enum CodingKeys: String, CodingKey { case status, services }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unavailable"
        services = try c.decodeIfPresent([String].self, forKey: .services) ?? []
    }
}

struct VaultVersion: Codable, Equatable, Identifiable {
    var label: String = ""
    var url: String = ""

    var id: String { url.isEmpty ? label : url }

    enum CodingKeys: String, CodingKey { case label, url }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
    }
}

struct VaultInfo: Codable, Equatable {
    var status: String = "unavailable" // found | none | unavailable
    var versions: [VaultVersion] = []

    enum CodingKeys: String, CodingKey { case status, versions }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unavailable"
        versions = try c.decodeIfPresent([VaultVersion].self, forKey: .versions) ?? []
    }
}

struct StremioInfo: Codable, Equatable {
    var status: String = "unavailable" // found | none | unavailable
    var bestName: String?

    enum CodingKeys: String, CodingKey { case status, bestName }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unavailable"
        bestName = try c.decodeIfPresent(String.self, forKey: .bestName)
    }

    /// A stream only counts as found when there is an actual release name.
    var foundName: String? {
        guard status == "found", let name = bestName, !name.isEmpty else { return nil }
        return name
    }
}

/// Regional availability from TMDB's watch/providers
/// endpoint, for the region the user picked in Settings
/// (1.7). Availability only: TMDB does not say whether the
/// audio-described track is offered there — the ADP
/// verdict stays the AD verdict.
struct RegionProviders: Codable, Equatable {
    var region: String = ""
    var status: String = "unavailable" // found | none | unavailable
    var flatrate: [String] = []
    var ads: [String] = []
    var rent: [String] = []
    var buy: [String] = []

    enum CodingKeys: String, CodingKey { case region, status, flatrate, ads, rent, buy }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "unavailable"
        flatrate = try c.decodeIfPresent([String].self, forKey: .flatrate) ?? []
        ads = try c.decodeIfPresent([String].self, forKey: .ads) ?? []
        rent = try c.decodeIfPresent([String].self, forKey: .rent) ?? []
        buy = try c.decodeIfPresent([String].self, forKey: .buy) ?? []
    }

    var isEmpty: Bool { flatrate.isEmpty && ads.isEmpty && rent.isEmpty && buy.isEmpty }
}

/// The full answer for one title.
struct TitleVerdict: Codable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    var imdbId: String?
    var seasons: Int?
    /// Brief plot summary from the bridge; may be empty.
    var overview: String = ""
    /// Artwork paths (2.7): additive/optional, like
    /// `providers` — absent from verdicts cached before
    /// the bridge passed artwork through.
    var posterPath: String? = nil
    var backdropPath: String? = nil
    /// Shows only, e.g. "Returning Series" or "Ended".
    /// Null for movies and when the bridge doesn't know.
    var showStatus: String?
    var adp: ADPInfo = ADPInfo()
    var vault: VaultInfo = VaultInfo()
    var stremio: StremioInfo = StremioInfo()
    /// Regional availability for the region asked about;
    /// nil in verdicts cached before 1.7 and when the
    /// bridge predates the providers lookup.
    var providers: RegionProviders?

    /// Stub used for watchlist/watched actions when the
    /// bridge can't be reached and no verdict is cached.
    init(tmdbId: Int, type: String, title: String, year: Int?, seasons: Int?) {
        self.tmdbId = tmdbId
        self.type = type
        self.title = title
        self.year = year
        self.imdbId = nil
        self.seasons = seasons
        self.overview = ""
        self.showStatus = nil
        self.providers = nil
    }

    enum CodingKeys: String, CodingKey {
        case tmdbId, type, title, year, imdbId, seasons, overview, showStatus
        case adp, vault, stremio, providers
        case posterPath, backdropPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "movie"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        imdbId = try c.decodeIfPresent(String.self, forKey: .imdbId)
        seasons = try c.decodeIfPresent(Int.self, forKey: .seasons)
        overview = try c.decodeIfPresent(String.self, forKey: .overview) ?? ""
        showStatus = try c.decodeIfPresent(String.self, forKey: .showStatus)
        adp = try c.decodeIfPresent(ADPInfo.self, forKey: .adp) ?? ADPInfo()
        vault = try c.decodeIfPresent(VaultInfo.self, forKey: .vault) ?? VaultInfo()
        stremio = try c.decodeIfPresent(StremioInfo.self, forKey: .stremio) ?? StremioInfo()
        providers = try c.decodeIfPresent(RegionProviders.self, forKey: .providers)
        posterPath = try c.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try c.decodeIfPresent(String.self, forKey: .backdropPath)
    }

    var ref: TitleRef {
        TitleRef(tmdbId: tmdbId, type: type, title: title, year: year,
                 overview: overview.isEmpty ? nil : overview,
                 posterPath: posterPath, backdropPath: backdropPath)
    }

    /// One-line status used on watchlist rows.
    var summaryLine: String {
        if vault.status == "found" { return "On Audio Vault" }
        if adp.status == "found", let first = adp.services.first {
            return adp.services.count > 1 ? "AD on \(first) and more" : "AD on \(first)"
        }
        if adp.status == "unavailable" && vault.status == "unavailable" {
            return "Couldn't check last time"
        }
        return "No AD found yet"
    }
}

// MARK: - Season episodes (GET /adscout/season)

struct SeasonEpisode: Codable, Equatable, Identifiable {
    var episode: Int
    var name: String
    var airDate: String?
    var runtime: Int?
    /// Episode still artwork (2.7): additive/optional,
    /// filled only when the bridge passes TMDB stills
    /// through.
    var stillPath: String? = nil

    var id: Int { episode }

    enum CodingKeys: String, CodingKey { case episode, name, airDate, runtime, stillPath }

    init(episode: Int, name: String, airDate: String? = nil, runtime: Int? = nil,
         stillPath: String? = nil) {
        self.episode = episode
        self.name = name
        self.airDate = airDate
        self.runtime = runtime
        self.stillPath = stillPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        episode = try c.decodeIfPresent(Int.self, forKey: .episode) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        airDate = try c.decodeIfPresent(String.self, forKey: .airDate)
        runtime = try c.decodeIfPresent(Int.self, forKey: .runtime)
        stillPath = try c.decodeIfPresent(String.self, forKey: .stillPath)
    }
}

/// One season's episode list, as fetched from the bridge
/// and cached in the snapshot for offline use.
struct SeasonResponse: Codable, Equatable {
    var tmdbId: Int
    var season: Int
    var episodes: [SeasonEpisode] = []

    enum CodingKeys: String, CodingKey { case tmdbId, season, episodes }

    init(tmdbId: Int, season: Int, episodes: [SeasonEpisode]) {
        self.tmdbId = tmdbId
        self.season = season
        self.episodes = episodes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        season = try c.decodeIfPresent(Int.self, forKey: .season) ?? 0
        episodes = try c.decodeIfPresent([SeasonEpisode].self, forKey: .episodes) ?? []
    }

    var sortedEpisodes: [SeasonEpisode] { episodes.sorted { $0.episode < $1.episode } }

    func episode(_ number: Int) -> SeasonEpisode? {
        episodes.first { $0.episode == number }
    }
}

// MARK: - Popular (GET /adscout/popular)

/// One row from GET /adscout/popular: a title the bridge
/// has confirmed has audio description, in TMDB
/// popularity order. Which list it arrived in (movies vs
/// shows) supplies its type — the payload carries none.
struct PopularItem: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var title: String
    var year: Int?
    var services: [String] = []
    /// Artwork paths (2.7): additive/optional, absent
    /// from payloads cached before the bridge passed
    /// artwork through.
    var posterPath: String? = nil
    var backdropPath: String? = nil

    var id: Int { tmdbId }

    enum CodingKeys: String, CodingKey { case tmdbId, title, year, services, posterPath, backdropPath }

    init(tmdbId: Int, title: String, year: Int?, services: [String],
         posterPath: String? = nil, backdropPath: String? = nil) {
        self.tmdbId = tmdbId
        self.title = title
        self.year = year
        self.services = services
        self.posterPath = posterPath
        self.backdropPath = backdropPath
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        services = try c.decodeIfPresent([String].self, forKey: .services) ?? []
        posterPath = try c.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try c.decodeIfPresent(String.self, forKey: .backdropPath)
    }

    func ref(as type: String) -> TitleRef {
        TitleRef(tmdbId: tmdbId, type: type, title: title, year: year,
                 posterPath: posterPath, backdropPath: backdropPath)
    }

    /// "AD on: Netflix, Prime Video" — shown under the
    /// title and spoken as part of the row's label.
    var servicesLine: String {
        services.isEmpty ? "Audio description available"
                         : "AD on: \(services.joined(separator: ", "))"
    }
}

/// The popular-with-AD lists. Also cached in the app
/// snapshot, so the Popular screen opens instantly on the
/// last good fetch while a fresh one loads.
struct PopularResponse: Codable, Equatable {
    var movies: [PopularItem] = []
    var shows: [PopularItem] = []

    var isEmpty: Bool { movies.isEmpty && shows.isEmpty }

    enum CodingKeys: String, CodingKey { case movies, shows }

    init() {}

    init(movies: [PopularItem], shows: [PopularItem]) {
        self.movies = movies
        self.shows = shows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        movies = try c.decodeIfPresent([PopularItem].self, forKey: .movies) ?? []
        shows = try c.decodeIfPresent([PopularItem].self, forKey: .shows) ?? []
    }
}

// MARK: - Browse (2.0: GET /adscout/genres, /browse, /browse-ad)

struct GenreItem: Codable, Identifiable, Equatable {
    var id: Int
    var name: String
}

struct GenresResponse: Codable {
    var movie: [GenreItem] = []
    var tv: [GenreItem] = []

    enum CodingKeys: String, CodingKey { case movie, tv }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        movie = try c.decodeIfPresent([GenreItem].self, forKey: .movie) ?? []
        tv = try c.decodeIfPresent([GenreItem].self, forKey: .tv) ?? []
    }
}

/// One page of category browsing: same row shape as search,
/// plus the paging counters for "Load more".
struct BrowseResponse: Codable {
    var results: [SearchResultItem] = []
    var page: Int = 1
    var totalPages: Int = 1

    enum CodingKeys: String, CodingKey { case results, page, totalPages }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        results = try c.decodeIfPresent([SearchResultItem].self, forKey: .results) ?? []
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 1
        totalPages = try c.decodeIfPresent(Int.self, forKey: .totalPages) ?? 1
    }
}

/// One row of the AD-confirmed browse: a title the bridge
/// has verified against the AD listings, with its services.
struct BrowseAdItem: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    var overview: String?
    var services: [String] = []
    /// Artwork paths (2.7): additive/optional.
    var posterPath: String? = nil
    var backdropPath: String? = nil

    var id: String { "\(type)-\(tmdbId)" }
    var typeLabel: String { type == "tv" ? "Show" : "Movie" }
    var ref: TitleRef {
        TitleRef(tmdbId: tmdbId, type: type, title: title, year: year, overview: overview,
                 posterPath: posterPath, backdropPath: backdropPath)
    }
    var servicesLine: String {
        services.isEmpty ? "Audio description available"
                         : "AD on: \(services.joined(separator: ", "))"
    }

    enum CodingKeys: String, CodingKey { case tmdbId, type, title, year, overview, services, posterPath, backdropPath }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "movie"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        overview = try c.decodeIfPresent(String.self, forKey: .overview)
        services = try c.decodeIfPresent([String].self, forKey: .services) ?? []
        posterPath = try c.decodeIfPresent(String.self, forKey: .posterPath)
        backdropPath = try c.decodeIfPresent(String.self, forKey: .backdropPath)
    }
}

struct BrowseAdResponse: Codable {
    var items: [BrowseAdItem] = []

    enum CodingKeys: String, CodingKey { case items }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([BrowseAdItem].self, forKey: .items) ?? []
    }
}

// MARK: - Local state

struct WatchEntry: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    var lastChecked: Date?
    var verdict: TitleVerdict?

    var id: String { "\(type)-\(tmdbId)" }
    var ref: TitleRef { TitleRef(tmdbId: tmdbId, type: type, title: title, year: year) }
}

/// Progress on one season of a show: which episodes he has
/// watched, how many episodes the season has (once fetched),
/// and whether he marked the whole season watched outright.
struct SeasonProgress: Codable, Equatable {
    var season: Int
    var episodeCount: Int?
    var watchedEpisodes: Set<Int> = []
    var markedComplete: Bool = false

    /// A season counts as watched when he marked it complete,
    /// or when the episode count is known and every episode
    /// is ticked.
    var isWatched: Bool {
        if markedComplete { return true }
        guard let count = episodeCount, count > 0 else { return false }
        return Set(1...count).isSubset(of: watchedEpisodes)
    }

    /// Anything ticked or marked at all.
    var hasProgress: Bool {
        markedComplete || !watchedEpisodes.isEmpty
    }

    /// Episodes counted as watched, capped at the known
    /// count; a marked-complete season counts in full.
    var watchedCount: Int {
        guard let count = episodeCount, count > 0 else { return watchedEpisodes.count }
        if markedComplete { return count }
        return min(watchedEpisodes.count, count)
    }
}

struct WatchedEntry: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    /// Movies: the day he marked it watched.
    var watchedDate: Date?
    /// Shows: per-season episode progress.
    var seasonProgress: [SeasonProgress] = []
    /// Shows: total seasons known when last fetched.
    var totalSeasons: Int?
    /// Shows (1.7): the season count the new-season check
    /// last confirmed, so a season is only news once.
    /// Falls back to `totalSeasons` until the check runs.
    var lastKnownSeasonCount: Int?
    /// Shows (1.7): episode count of the latest season,
    /// when a fetched episode list has provided it.
    var lastKnownLatestEpisodeCount: Int?

    init(tmdbId: Int, type: String, title: String, year: Int?,
         watchedDate: Date?, seasonProgress: [SeasonProgress], totalSeasons: Int?,
         lastKnownSeasonCount: Int? = nil, lastKnownLatestEpisodeCount: Int? = nil) {
        self.tmdbId = tmdbId
        self.type = type
        self.title = title
        self.year = year
        self.watchedDate = watchedDate
        self.seasonProgress = seasonProgress
        self.totalSeasons = totalSeasons
        self.lastKnownSeasonCount = lastKnownSeasonCount
        self.lastKnownLatestEpisodeCount = lastKnownLatestEpisodeCount
    }

    enum CodingKeys: String, CodingKey {
        case tmdbId, type, title, year, watchedDate, seasonProgress, totalSeasons
        case lastKnownSeasonCount, lastKnownLatestEpisodeCount
        /// 1.0/1.1 snapshots stored whole watched seasons
        /// under this key; decoded once and migrated.
        case seasonsWatched
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tmdbId = try c.decodeIfPresent(Int.self, forKey: .tmdbId) ?? 0
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "movie"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        watchedDate = try c.decodeIfPresent(Date.self, forKey: .watchedDate)
        totalSeasons = try c.decodeIfPresent(Int.self, forKey: .totalSeasons)
        lastKnownSeasonCount = try c.decodeIfPresent(Int.self, forKey: .lastKnownSeasonCount)
        lastKnownLatestEpisodeCount = try c.decodeIfPresent(Int.self, forKey: .lastKnownLatestEpisodeCount)
        if let progress = try c.decodeIfPresent([SeasonProgress].self, forKey: .seasonProgress) {
            seasonProgress = progress
        } else if let legacy = try c.decodeIfPresent([Int].self, forKey: .seasonsWatched) {
            // Migration: a season he had marked watched in
            // 1.1 becomes a marked-complete season now.
            seasonProgress = legacy.map {
                SeasonProgress(season: $0, episodeCount: nil, watchedEpisodes: [], markedComplete: true)
            }
        } else {
            seasonProgress = []
        }
    }

    /// Explicit encoder: `seasonsWatched` is a decode-only
    /// legacy key, so synthesis can't be used.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tmdbId, forKey: .tmdbId)
        try c.encode(type, forKey: .type)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(watchedDate, forKey: .watchedDate)
        try c.encode(seasonProgress, forKey: .seasonProgress)
        try c.encodeIfPresent(totalSeasons, forKey: .totalSeasons)
        try c.encodeIfPresent(lastKnownSeasonCount, forKey: .lastKnownSeasonCount)
        try c.encodeIfPresent(lastKnownLatestEpisodeCount, forKey: .lastKnownLatestEpisodeCount)
    }

    var id: String { "\(type)-\(tmdbId)" }
    var ref: TitleRef { TitleRef(tmdbId: tmdbId, type: type, title: title, year: year) }

    // MARK: Derived season state

    func progress(for season: Int) -> SeasonProgress? {
        seasonProgress.first { $0.season == season }
    }

    func isSeasonWatched(_ season: Int) -> Bool {
        progress(for: season)?.isWatched ?? false
    }

    /// Season numbers that count as fully watched.
    /// Specials (season 0) never count toward the show's
    /// main season totals, so they are filtered out here
    /// and in the lines built from this list.
    var seasonsWatched: [Int] {
        seasonProgress.filter { $0.season >= 1 && $0.isWatched }.map { $0.season }.sorted()
    }

    var hasAnyProgress: Bool {
        seasonProgress.contains { $0.hasProgress }
    }

    /// Every season watched, when the total is known.
    var isFullyWatched: Bool {
        guard type == "tv", let total = totalSeasons, total > 0 else { return false }
        return (1...total).allSatisfy { isSeasonWatched($0) }
    }

    var seasonsLine: String {
        let list = seasonsWatched.map(String.init).joined(separator: ", ")
        return list.isEmpty ? "No seasons watched yet" : "Seasons \(list)"
    }

    var progressLine: String? {
        guard type == "tv", let total = totalSeasons, total > 0 else { return nil }
        return "\(seasonsWatched.count) of \(total) seasons"
    }

    /// Seasons started but not finished, fewest first.
    var inProgressSeasons: [SeasonProgress] {
        seasonProgress
            .filter { !$0.isWatched && !($0.watchedEpisodes.isEmpty) }
            .sorted { $0.season < $1.season }
    }

    /// Overall episode totals across the seasons whose
    /// episode counts are known (from progress, or from
    /// `countFor` — the store's episode-list cache).
    /// Nil when no count is known at all.
    func episodeTotals(countFor: (Int) -> Int?) -> (watched: Int, total: Int)? {
        let highest = max(totalSeasons ?? 0, seasonProgress.map { $0.season }.max() ?? 0)
        guard highest > 0 else { return nil }
        var watched = 0
        var total = 0
        for season in 1...highest {
            let progress = self.progress(for: season)
            guard let count = progress?.episodeCount ?? countFor(season), count > 0 else { continue }
            total += count
            if let progress = progress {
                watched += progress.markedComplete ? count : min(progress.watchedEpisodes.count, count)
            }
        }
        return total > 0 ? (watched, total) : nil
    }
}

/// One AD-confirmed recommendation (2.4), from the
/// bridge's TMDB recommendations+similar, ADP-checked.
/// Used by "More like this" (title pages) and "Picked
/// for you" (Home).
struct RecommendationItem: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    var services: [String] = []
    /// Artwork paths (2.7): additive/optional.
    var posterPath: String? = nil
    var backdropPath: String? = nil
    var id: String { "\(type)-\(tmdbId)" }
    var ref: TitleRef {
        TitleRef(tmdbId: tmdbId, type: type, title: title, year: year,
                 posterPath: posterPath, backdropPath: backdropPath)
    }
}

struct RecommendationsResponse: Codable {
    var items: [RecommendationItem] = []
}

/// TMDB's latest aired / next announced episode for a
/// show (2.4), for Home's New episodes row.
struct ShowUpdate: Codable, Identifiable {
    var tmdbId: Int
    var status: String?
    var lastSeason: Int?
    var lastEpisode: Int?
    var lastName: String?
    var lastAirDate: String?
    var nextSeason: Int?
    var nextEpisode: Int?
    var nextAirDate: String?
    var id: Int { tmdbId }
}

struct ShowUpdatesResponse: Codable {
    var shows: [ShowUpdate] = []
}

/// One "new episode is out" row on Home (2.4).
struct NewEpisodeRow: Identifiable {
    var ref: TitleRef
    var line: String
    var id: String { ref.id + "|" + line }
}

/// One "keep watching" row on Home: the next episode he
/// hasn't seen in a show he has started.
struct ContinueItem: Identifiable {
    var ref: TitleRef
    var season: Int
    var episode: Int
    var episodeName: String?

    var id: String { "\(ref.id)-s\(season)e\(episode)" }

    var line: String {
        var text = "\(ref.title) — Season \(season), Episode \(episode)"
        if let name = episodeName, !name.isEmpty { text += ": \(name)" }
        return text
    }
}

/// A "New for you" hit on Home, produced by watchlist diffing.
struct Hit: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var reason: String
    var date: Date

    var id: String { "\(type)-\(tmdbId)-\(reason)" }
    var ref: TitleRef { TitleRef(tmdbId: tmdbId, type: type, title: title, year: nil) }
}

// MARK: - Recently viewed (1.7; full history 1.8)

/// One entry in the offline verdict history: the last
/// verdict fetched for a title, and when it was fetched.
/// Capped at the most recent 500 in the store.
struct RecentEntry: Codable, Identifiable, Equatable {
    var tmdbId: Int
    var type: String
    var title: String
    var year: Int?
    var verdict: TitleVerdict
    var lastChecked: Date

    var id: String { "\(type)-\(tmdbId)" }
    var ref: TitleRef {
        TitleRef(tmdbId: tmdbId, type: type, title: title, year: year,
                 overview: verdict.overview.isEmpty ? nil : verdict.overview,
                 posterPath: verdict.posterPath, backdropPath: verdict.backdropPath)
    }
}

// MARK: - Regions (1.7)

/// A region the user can pick in Settings for the TMDB
/// watch-providers lookup. The ADP verdict stays US-based
/// regardless — this only changes the availability list.
struct ScoutRegion: Identifiable, Hashable {
    var code: String
    var name: String

    var id: String { code }

    static let all: [ScoutRegion] = [
        ScoutRegion(code: "US", name: "United States"),
        ScoutRegion(code: "GB", name: "United Kingdom"),
        ScoutRegion(code: "JP", name: "Japan"),
        ScoutRegion(code: "DE", name: "Germany"),
        ScoutRegion(code: "CA", name: "Canada"),
        ScoutRegion(code: "AU", name: "Australia"),
    ]

    static func name(for code: String) -> String {
        all.first { $0.code == code }?.name ?? code
    }
}

// MARK: - My services (1.7)

/// The streaming services the user can say they have, in
/// Settings. Names match the names the Audio Description
/// Project returns, with a tolerant matcher for its
/// variants ("Max" for HBO Max, "Pluto" for Pluto TV…).
enum ServiceCatalog {
    static let all: [String] = [
        "Netflix", "Prime Video", "Paramount+", "Disney+", "Hulu",
        "HBO Max", "Apple TV+", "Apple TV Store", "Peacock",
        "Pluto TV", "Tubi", "Crunchyroll", "AMC+", "Starz",
        "Showtime", "Discovery+", "MGM+", "BritBox",
        "The Roku Channel", "Xumo Play", "Fandango at Home",
    ]

    /// Services that are genuinely free with ads. Only
    /// these are ever labelled "free" in the ranked
    /// verdict — anything not listed here is never guessed
    /// at, it just keeps its listed order.
    static let freeWithAds: Set<String> = [
        "Pluto TV", "Tubi", "The Roku Channel", "Xumo Play",
    ]

    /// Spelling variants ADP is known to use, mapped to
    /// the canonical catalog name.
    private static let aliases: [String: String] = [
        "max": "HBO Max",
        "hbo max": "HBO Max",
        "pluto": "Pluto TV",
        "pluto tv": "Pluto TV",
        "amazon prime video": "Prime Video",
        "prime video": "Prime Video",
        "apple tv plus": "Apple TV+",
        "apple tv+": "Apple TV+",
        "paramount plus": "Paramount+",
        "paramount+": "Paramount+",
        "disney plus": "Disney+",
        "disney+": "Disney+",
        "roku channel": "The Roku Channel",
        "the roku channel": "The Roku Channel",
    ]

    /// The canonical catalog name for a service name from
    /// any source, or nil when it isn't in the catalog.
    static func canonical(_ name: String) -> String? {
        let key = name.trimmingCharacters(in: .whitespaces).lowercased()
        if let alias = aliases[key] { return alias }
        return all.first { $0.lowercased() == key }
    }

    static func isFree(_ service: String) -> Bool {
        guard let canonical = canonical(service) else { return false }
        return freeWithAds.contains(canonical)
    }

    /// Whether an ADP-listed service is one the user has,
    /// comparing canonical names on both sides.
    static func isOwned(_ service: String, myServices: [String]) -> Bool {
        guard let target = canonical(service) else { return false }
        return myServices.contains { canonical($0) == target }
    }
}

// MARK: - Audio Vault media (2.2)

/// One episode inside a vault item, as the bridge's
/// library lists it (PC copies) — the file name stays
/// bridge-side; the app streams by item + episode id.
struct VaultLibraryEpisode: Codable, Identifiable {
    var id: String
    var name: String
    var size: Int = 0
}

/// A downloaded vault item on the PC: a movie file or one
/// season of a show, unpacked and indexed by the bridge.
struct VaultLibraryItem: Codable, Identifiable {
    var id: String
    var title: String
    var type: String
    var season: Int?
    var label: String = ""
    var tmdbId: Int?
    var addedAt: Double = 0
    var episodes: [VaultLibraryEpisode] = []
}

struct VaultLibraryResponse: Codable {
    var items: [VaultLibraryItem] = []
}

/// One PC fetch job, as the bridge reports it.
struct VaultJob: Codable, Identifiable {
    var id: String
    var title: String
    var label: String = ""
    var state: String // queued | downloading | unpacking | done | failed | needs-login
    var error: String?
    var note: String?
    var itemId: String?
    var at: Double = 0
    /// For the Retry action (2.5): the original vault
    /// download URL and the title context, so the vault
    /// browser can be reopened right at the download
    /// after a fresh sign-in.
    var url: String?
    var type: String?
    var season: Int?
    var tmdbId: Int?
}

/// The player's last session (2.5), saved so a relaunch
/// restores the queue paused where he left it — the
/// Netflix/podcast behavior. VaultPlayable itself isn't
/// Codable (live URLs/headers); this is its saved shape.
struct VaultSessionItem: Codable {
    var positionKey: String
    var showTitle: String
    var episodeName: String
    var urlString: String
    var headers: [String: String] = [:]
    var tmdbId: Int = 0
    var rawTitle: String = ""
    var mediaType: String = "movie"
    var season: Int?
    var episodeNumber: Int = 1
    var seasonEpisodeCount: Int = 1

    init(_ p: VaultPlayable) {
        positionKey = p.positionKey
        showTitle = p.showTitle
        episodeName = p.episodeName
        urlString = p.url.absoluteString
        headers = p.headers
        tmdbId = p.tmdbId
        rawTitle = p.rawTitle
        mediaType = p.mediaType
        season = p.season
        episodeNumber = p.episodeNumber
        seasonEpisodeCount = p.seasonEpisodeCount
    }

    var playable: VaultPlayable? {
        guard let url = URL(string: urlString) else { return nil }
        return VaultPlayable(
            positionKey: positionKey, showTitle: showTitle,
            episodeName: episodeName, url: url, headers: headers,
            tmdbId: tmdbId, rawTitle: rawTitle, mediaType: mediaType,
            season: season, episodeNumber: episodeNumber,
            seasonEpisodeCount: seasonEpisodeCount
        )
    }
}

struct VaultSession: Codable {
    var items: [VaultSessionItem] = []
    var index: Int = 0
}

struct VaultJobsResponse: Codable {
    var jobs: [VaultJob] = []
}

struct VaultFetchResponse: Codable {
    var jobId: String
}

/// A vault item downloaded onto the phone itself. Files
/// live under the app's VaultDownloads folder, one folder
/// per item, named by the item id; `file` is the bare file
/// name inside that folder.
struct VaultLocalEpisode: Codable, Identifiable, Equatable {
    var name: String
    var file: String
    var id: String { file }
}

struct VaultLocalItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var type: String
    var season: Int?
    var label: String = ""
    var tmdbId: Int?
    var addedAt: Double = 0
    var episodes: [VaultLocalEpisode] = []
}
