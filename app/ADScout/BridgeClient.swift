import Foundation

enum BridgeError: Error {
    case badSettings
    case http(Int)
    case unreachable
}

/// Talks to the Yapbuster endpoints on the user's own bridge.
/// Patient timeouts: the bridge sometimes has to fetch and
/// parse slow listing sites, so nothing here is in a hurry.
struct BridgeClient {
    var baseURLString: String
    var key: String

    private var session: URLSession { BridgeSessions.shared.standard }

    /// The popular list's first-ever build server-side can
    /// take up to a minute, so this session waits longer
    /// before giving up. Later calls are cached bridge-side
    /// and come back fast.
    private var slowSession: URLSession { BridgeSessions.shared.slow }

    private func makeRequest(path: String, queryItems: [URLQueryItem]) throws -> URLRequest {
        let trimmed = baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard var components = URLComponents(string: trimmed + path) else {
            throw BridgeError.badSettings
        }
        if !queryItems.isEmpty { components.queryItems = queryItems }
        guard let url = components.url else { throw BridgeError.badSettings }
        var request = URLRequest(url: url)
        request.setValue(key, forHTTPHeaderField: "X-Bridge-Key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func get<T: Decodable>(path: String, queryItems: [URLQueryItem]) async throws -> T {
        try await get(path: path, queryItems: queryItems, session: session)
    }

    private func get<T: Decodable>(path: String, queryItems: [URLQueryItem], session: URLSession) async throws -> T {
        let request = try makeRequest(path: path, queryItems: queryItems)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw BridgeError.unreachable
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw BridgeError.http(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BridgeError.unreachable
        }
    }

    func search(query: String, page: Int = 1) async throws -> SearchResponse {
        return try await get(
            path: "/adscout/search",
            queryItems: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "page", value: String(page)),
            ]
        )
    }


    // MARK: - Audio Vault media (2.2)

    private func post<T: Decodable>(path: String, body: [String: Any]) async throws -> T {
        var request = try makeRequest(path: path, queryItems: [])
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw BridgeError.unreachable
        }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw BridgeError.http(http.statusCode)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw BridgeError.unreachable
        }
    }

    /// One diagnostics line to the bridge's applog;
    /// failures are ignored by design.
    func postApplog(_ message: String) async {
        guard var request = try? makeRequest(path: "/applog", queryItems: []) else { return }
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["msg": message])
        _ = try? await session.data(for: request)
    }

    /// Hand a vault download to the PC: it fetches with the
    /// session cookies from the in-app vault browser,
    /// unpacks, indexes, and streams it back on demand.
    func vaultFetch(url: String, cookie: String, title: String, type: String,
                    season: Int?, label: String, tmdbId: Int?) async throws -> String {
        var body: [String: Any] = [
            "url": url, "cookie": cookie, "title": title,
            "type": type, "label": label,
        ]
        if let season { body["season"] = season }
        if let tmdbId { body["tmdbId"] = tmdbId }
        let response: VaultFetchResponse = try await post(path: "/adscout/vault-fetch", body: body)
        return response.jobId
    }

    func vaultLibrary() async throws -> [VaultLibraryItem] {
        let response: VaultLibraryResponse = try await get(path: "/adscout/vault-library", queryItems: [])
        return response.items
    }

    /// AD-confirmed recommendations for a title (2.4).
    func recommendations(tmdbId: Int, type: String) async throws -> [RecommendationItem] {
        let response: RecommendationsResponse = try await get(
            path: "/adscout/recommendations",
            queryItems: [URLQueryItem(name: "tmdbId", value: String(tmdbId)),
                         URLQueryItem(name: "type", value: type)])
        return response.items
    }

    /// Latest aired / next episode per show (2.4).
    func showUpdates(ids: [Int]) async throws -> [ShowUpdate] {
        let response: ShowUpdatesResponse = try await get(
            path: "/adscout/show-updates",
            queryItems: [URLQueryItem(name: "ids", value: ids.map(String.init).joined(separator: ","))])
        return response.shows
    }

    func vaultJobs() async throws -> [VaultJob] {
        let response: VaultJobsResponse = try await get(path: "/adscout/vault-jobs", queryItems: [])
        return response.jobs
    }

    func vaultDeleteEpisode(id: String, ep: String) async throws {
        struct OK: Decodable { var ok: Bool }
        let _: OK = try await post(path: "/adscout/vault-delete-episode", body: ["id": id, "ep": ep])
    }

    func vaultDelete(id: String) async throws {
        struct OK: Decodable { var ok: Bool }
        let _: OK = try await post(path: "/adscout/vault-delete", body: ["id": id])
    }

    /// Streaming URL for one PC episode, plus the header
    /// AVPlayer must carry (the bridge key never goes in a
    /// URL).
    func vaultStreamURL(item: String, ep: String) -> URL? {
        let trimmed = baseURLString.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        var components = URLComponents(string: trimmed + "/adscout/vault-stream")
        components?.queryItems = [
            URLQueryItem(name: "item", value: item),
            URLQueryItem(name: "ep", value: ep),
        ]
        return components?.url
    }

    var streamHeaders: [String: String] { ["X-Bridge-Key": key] }

    /// The region only steers the bridge's TMDB
    /// watch-providers lookup (1.7); the AD verdict itself
    /// is region-independent. Bridges older than 1.7
    /// ignore the parameter and simply return no
    /// providers field.
    func title(tmdbId: Int, type: String, region: String = "US") async throws -> TitleVerdict {
        return try await get(
            path: "/adscout/title",
            queryItems: [
                URLQueryItem(name: "tmdbId", value: String(tmdbId)),
                URLQueryItem(name: "type", value: type),
                URLQueryItem(name: "region", value: region)
            ]
        )
    }

    func season(tmdbId: Int, season: Int) async throws -> SeasonResponse {
        return try await get(
            path: "/adscout/season",
            queryItems: [
                URLQueryItem(name: "tmdbId", value: String(tmdbId)),
                URLQueryItem(name: "season", value: String(season))
            ]
        )
    }

    /// The most popular movies and shows confirmed to have
    /// AD. Uses the slow session: the first-ever call can
    /// take up to a minute while the bridge builds the list.
    func popular() async throws -> PopularResponse {
        return try await get(path: "/adscout/popular", queryItems: [], session: slowSession)
    }

    /// Movies and shows that most recently gained AD,
    /// per the Audio Description Project's recent
    /// additions. Same payload shape as /adscout/popular
    /// (see docs/newly-described-endpoint.md). Uses the
    /// slow session for the same reason. Bridges that
    /// don't serve it yet answer 404, which `get` surfaces
    /// as BridgeError.http(404).
    func newlyDescribed() async throws -> PopularResponse {
        return try await get(path: "/adscout/newly-described", queryItems: [], session: slowSession)
    }

    /// TMDB's genre lists for the Browse screen (2.0).
    func genres() async throws -> GenresResponse {
        return try await get(path: "/adscout/genres", queryItems: [])
    }

    /// One page of category browsing (2.0). Sort is
    /// "popular", "alpha" or "newest".
    func browse(type: String, genreId: Int, sort: String, page: Int) async throws -> BrowseResponse {
        return try await get(
            path: "/adscout/browse",
            queryItems: [
                URLQueryItem(name: "type", value: type),
                URLQueryItem(name: "genre", value: String(genreId)),
                URLQueryItem(name: "sort", value: sort),
                URLQueryItem(name: "page", value: String(page)),
            ]
        )
    }

    /// The AD-confirmed browse for one category (2.0): the
    /// bridge checks candidates against the AD listings,
    /// which can take up to a minute on a cold cache — slow
    /// session, like Popular.
    func browseAd(type: String, genreId: Int) async throws -> BrowseAdResponse {
        return try await get(
            path: "/adscout/browse-ad",
            queryItems: [
                URLQueryItem(name: "type", value: type),
                URLQueryItem(name: "genre", value: String(genreId)),
            ],
            session: slowSession
        )
    }

    /// Cheap reachability check for Settings' Test
    /// connection button: the bridge's open /health route,
    /// with a short timeout so a dead address fails fast.
    func ping() async -> Bool {
        guard let request = try? makeRequest(path: "/health", queryItems: []) else { return false }
        guard let (_, response) = try? await BridgeSessions.shared.ping.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return http.statusCode == 200
    }
}

/// The app's URLSessions, created once and shared (1.9).
/// A URLSession is heavyweight — its own connection pool
/// and queues — and it retains itself until invalidated,
/// so building one per request, as BridgeClient used to,
/// leaked a session on every call and never reused a
/// connection to the bridge. The app loads no images, so
/// the response cache only ever holds small bridge JSON;
/// it is given an explicit bound anyway.
private final class BridgeSessions {
    static let shared = BridgeSessions()

    let standard: URLSession
    let slow: URLSession
    let ping: URLSession

    private init() {
        func make(requestTimeout: TimeInterval, resourceTimeout: TimeInterval,
                  waitsForConnectivity: Bool) -> URLSession {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = requestTimeout
            config.timeoutIntervalForResource = resourceTimeout
            config.waitsForConnectivity = waitsForConnectivity
            config.urlCache = URLCache(memoryCapacity: 2 * 1024 * 1024,
                                       diskCapacity: 16 * 1024 * 1024,
                                       diskPath: "ADScoutBridgeCache")
            return URLSession(configuration: config)
        }
        standard = make(requestTimeout: 30, resourceTimeout: 90, waitsForConnectivity: true)
        slow = make(requestTimeout: 90, resourceTimeout: 120, waitsForConnectivity: true)
        ping = make(requestTimeout: 10, resourceTimeout: 15, waitsForConnectivity: false)
    }
}
