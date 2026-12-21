import Foundation
import Observation
import os

// MARK: - Media reference

/// What the viewer is rating — upstream's `TrackingMediaReference` narrowed to the fields Trakt,
/// Simkl and MDBList need for ratings.
struct RatingMediaReference: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case movie
        case show
        case anime
    }

    struct Episode: Hashable, Sendable {
        var season: Int?
        var number: Int
        var title: String?
        var videoId: String?
        var tmdbId: Int64?
        var tvdbId: Int64?
    }

    var kind: Kind
    var contentId: String
    var title: String?
    var year: Int?
    /// External ids keyed by provider (`imdb`, `tmdb`, `tvdb`, `trakt`, `mal`, `simkl`, `kitsu`,
    /// `anidb`, `anilist`), normalised to lowercase non-blank values.
    var ids: [String: String]
    var episode: Episode?

    var isMovie: Bool { kind == .movie && episode == nil }

    var stableKey: String {
        let base = "\(kind.rawValue):\(contentId)"
        guard let episode else { return base }
        return "\(base):\(episode.season ?? -1):\(episode.number)"
    }

    func id(_ key: String) -> String? {
        ids[key]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfBlank
    }

    func intId(_ key: String) -> Int? {
        id(key).flatMap(Int.init)
    }

    func int64Id(_ key: String) -> Int64? {
        id(key).flatMap(Int64.init)
    }

    var hasTraktId: Bool {
        intId("trakt") != nil || id("imdb") != nil || intId("tmdb") != nil || intId("tvdb") != nil
    }

    var hasMDBListId: Bool {
        id("imdb") != nil || int64Id("tmdb") != nil || int64Id("tvdb") != nil || int64Id("trakt") != nil
    }

    var hasSimklId: Bool {
        ["simkl", "imdb", "tmdb", "tvdb", "mal", "anidb", "anilist", "kitsu"].contains { id($0) != nil }
    }

    /// Upstream's `Meta.ratingReference(episode:)`.
    static func from(meta: Meta, episode: Video? = nil) -> RatingMediaReference {
        var ids = meta.preview().trackingIds
        if ids["imdb"] == nil, let imdb = meta.imdbId?.nilIfBlank {
            ids["imdb"] = imdb
        }
        if ids["imdb"] == nil, meta.id.lowercased().hasPrefix("tt") {
            ids["imdb"] = meta.id
        }
        // Parse prefixed ids like `tmdb:278`, `tvdb:123`, `mal:5114`, `kitsu:123` if not already set.
        let parts = meta.id.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2 {
            let prefix = parts[0].lowercased()
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, ids[prefix] == nil,
               ["imdb", "tmdb", "tvdb", "trakt", "mal", "simkl", "kitsu", "anidb", "anilist"].contains(prefix) {
                ids[prefix] = value
            }
        }

        let isAnime = meta.apiType.lowercased() == "anime"
            || ids["mal"] != nil || ids["kitsu"] != nil || ids["anilist"] != nil || ids["anidb"] != nil
        let kind: Kind = if meta.type == .movie && !isAnime {
            .movie
        } else if isAnime && meta.type != .movie {
            .anime
        } else {
            .show
        }

        let ep: Episode? = episode.flatMap { video in
            guard let number = video.episode else { return nil }
            return Episode(
                season: video.season,
                number: number,
                title: video.name ?? video.title,
                videoId: video.id
            )
        }

        return RatingMediaReference(
            kind: kind,
            contentId: meta.id,
            title: meta.name,
            year: meta.preview().year,
            ids: ids,
            episode: ep
        )
    }
}

// MARK: - Stored rating record

struct ViewerRatingRecord: Hashable, Sendable {
    enum ItemType: String, Hashable, Sendable {
        case movie
        case show
        case season
        case episode
    }

    var type: ItemType
    var ids: [String: String]
    var rating: Double
    var ratedAt: String?
    var season: Int?
    var episode: Int?
    var episodeTmdbId: Int64?
    var episodeTvdbId: Int64?
    /// Simkl library bucket (`movies`, `shows`, `anime`) when known, so anime writes use `"anime"`.
    var simklMediaType: SimklMediaType?

    func matches(_ media: RatingMediaReference) -> Bool {
        let expectedType: ItemType = if media.episode != nil {
            .episode
        } else if media.kind == .movie {
            .movie
        } else {
            .show
        }
        guard type == expectedType else { return false }
        guard Self.idsOverlap(ids, media.ids) else { return false }
        guard expectedType == .episode, let ep = media.episode else { return true }
        if let eTmdb = episodeTmdbId, let targetTmdb = ep.tmdbId, eTmdb == targetTmdb { return true }
        if let eTvdb = episodeTvdbId, let targetTvdb = ep.tvdbId, eTvdb == targetTvdb { return true }
        return season == ep.season && episode == ep.number
    }

    static func idsOverlap(_ lhs: [String: String], _ rhs: [String: String]) -> Bool {
        for key in ["simkl", "trakt", "imdb", "tmdb", "tvdb", "mal", "anidb", "anilist", "kitsu"] {
            if let a = lhs[key]?.nilIfBlank, let b = rhs[key]?.nilIfBlank,
               a.caseInsensitiveCompare(b) == .orderedSame {
                return true
            }
        }
        return false
    }
}

// MARK: - Formatting & shared rules

enum ViewerRatings {
    static let maxScore = 10

    /// Upstream's `formatRating`: whole numbers without a decimal point (`"8"`), fractional ratings
    /// to one decimal place (`"8.5"`).
    static func format(_ value: Double) -> String {
        if value == floor(value) {
            return String(Int(value))
        }
        return String(format: "%.1f", value)
    }

    static func supports(_ media: RatingMediaReference, provider: TrackingProviderId) -> Bool {
        switch provider {
        case .trakt:
            return media.hasTraktId && (media.episode == nil || media.episode?.season != nil)
        case .simkl:
            return media.episode == nil && media.hasSimklId
        case .mdblist:
            return media.hasMDBListId && (media.episode == nil || media.episode?.season != nil || media.episode?.tmdbId != nil || media.episode?.tvdbId != nil)
        }
    }
}

// MARK: - Trakt wire contract (`TraktRatings.kt`)

enum TraktRatingsWire {
    /// Encodes `POST /sync/ratings` and `POST /sync/ratings/remove` matching `TraktRatingsRequestDto`.
    static func requestBody(media: RatingMediaReference, rating: Int?) -> Data? {
        var idsObj: [String: Any] = [:]
        if let trakt = media.intId("trakt") { idsObj["trakt"] = trakt }
        if let imdb = media.id("imdb") { idsObj["imdb"] = imdb }
        if let tmdb = media.intId("tmdb") { idsObj["tmdb"] = tmdb }
        if let tvdb = media.intId("tvdb") { idsObj["tvdb"] = tvdb }
        guard !idsObj.isEmpty else { return nil }

        let root: [String: Any]
        if let ep = media.episode {
            guard let season = ep.season else { return nil }
            var epObj: [String: Any] = ["number": ep.number]
            if let rating { epObj["rating"] = rating }
            let seasonObj: [String: Any] = ["number": season, "episodes": [epObj]]
            let showObj: [String: Any] = ["ids": idsObj, "seasons": [seasonObj]]
            root = ["shows": [showObj]]
        } else if media.kind == .movie {
            var movieObj: [String: Any] = ["ids": idsObj]
            if let rating { movieObj["rating"] = rating }
            root = ["movies": [movieObj]]
        } else {
            var showObj: [String: Any] = ["ids": idsObj]
            if let rating { showObj["rating"] = rating }
            root = ["shows": [showObj]]
        }
        return try? JSONSerialization.data(withJSONObject: root)
    }

    /// Upstream's `TraktRatings.rate` success check: `not_found` must be empty, and adds must
    /// report at least one added movie, show, or episode.
    static func isWriteSuccess(removing: Bool, data: Data) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return false
        }
        if let notFound = obj["not_found"] as? [String: Any] {
            for key in ["movies", "shows", "seasons", "episodes"] {
                if let arr = notFound[key] as? [Any], !arr.isEmpty { return false }
            }
        }
        if removing { return true }
        guard let added = obj["added"] as? [String: Any] else { return false }
        let count = (added["movies"] as? Int ?? 0)
            + (added["shows"] as? Int ?? 0)
            + (added["episodes"] as? Int ?? 0)
        return count > 0
    }

    /// Decodes `GET /sync/ratings/{movies|shows|episodes}`.
    static func decodeList(_ data: Data) -> [ViewerRatingRecord] {
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }
        return array.compactMap { row in
            guard let rating = numberValue(row["rating"]), rating > 0, rating <= 10 else { return nil }
            let ratedAt = row["rated_at"] as? String
            let typeStr = (row["type"] as? String)?.lowercased()

            if typeStr == "episode" || row["episode"] != nil {
                guard let show = row["show"] as? [String: Any],
                      let ep = row["episode"] as? [String: Any],
                      let season = intValue(ep["season"]),
                      let number = intValue(ep["number"]) else { return nil }
                let ids = extractIds(show["ids"] as? [String: Any])
                guard !ids.isEmpty else { return nil }
                let epIds = extractIds(ep["ids"] as? [String: Any])
                return ViewerRatingRecord(
                    type: .episode, ids: ids, rating: rating, ratedAt: ratedAt,
                    season: season, episode: number,
                    episodeTmdbId: epIds["tmdb"].flatMap(Int64.init),
                    episodeTvdbId: epIds["tvdb"].flatMap(Int64.init)
                )
            }
            if typeStr == "movie" || row["movie"] != nil {
                guard let movie = row["movie"] as? [String: Any] else { return nil }
                let ids = extractIds(movie["ids"] as? [String: Any])
                guard !ids.isEmpty else { return nil }
                return ViewerRatingRecord(type: .movie, ids: ids, rating: rating, ratedAt: ratedAt)
            }
            if let show = row["show"] as? [String: Any] {
                let ids = extractIds(show["ids"] as? [String: Any])
                guard !ids.isEmpty else { return nil }
                return ViewerRatingRecord(type: .show, ids: ids, rating: rating, ratedAt: ratedAt)
            }
            return nil
        }
    }
}

// MARK: - Simkl wire contract (`SimklRatings.kt`)

enum SimklRatingsWire {
    /// Upstream's `buildSimklRatingBody`: movies go in `"movies"`, anime in `"anime"` when rating
    /// and `"shows"` when removing, shows in `"shows"` (or `"anime"` if the library entry is anime).
    static func requestBody(
        media: RatingMediaReference,
        knownType: SimklMediaType? = nil,
        rating: Int?
    ) -> Data? {
        let isAnime = knownType == .anime || (knownType == nil && media.kind == .anime)
        let bucket: String
        if isAnime {
            bucket = rating == nil ? "shows" : "anime"
        } else if knownType == .movies || (knownType == nil && media.kind == .movie) {
            bucket = "movies"
        } else {
            bucket = "shows"
        }

        var item: [String: Any] = [:]
        if let rating { item["rating"] = rating }
        if let title = media.title?.nilIfBlank { item["title"] = title }
        if let year = media.year { item["year"] = year }

        var idsObj: [String: Any] = [:]
        for key in ["simkl", "imdb", "tmdb", "tvdb", "mal", "anidb", "anilist", "kitsu"] {
            if let value = media.id(key) {
                idsObj[key] = value
            }
        }
        if !idsObj.isEmpty { item["ids"] = idsObj }
        return try? JSONSerialization.data(withJSONObject: [bucket: [item]])
    }

    /// Upstream's `simklNotFoundCount`.
    static func notFoundCount(_ data: Data) -> Int {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let notFound = obj["not_found"] as? [String: Any] else { return 0 }
        return notFound.values.reduce(0) { sum, value in
            sum + ((value as? [Any])?.count ?? 0)
        }
    }

    /// Decodes rated items from `GET /sync/all-items/` (movies, shows, anime).
    static func decodeAllItems(_ data: Data) -> [ViewerRatingRecord] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return []
        }
        var out: [ViewerRatingRecord] = []
        let buckets: [(String, SimklMediaType, ViewerRatingRecord.ItemType, String)] = [
            ("movies", .movies, .movie, "movie"),
            ("shows", .shows, .show, "show"),
            ("anime", .anime, .show, "show")
        ]
        for (bucket, simklType, itemType, mediaKey) in buckets {
            guard let rows = obj[bucket] as? [[String: Any]] else { continue }
            for row in rows {
                guard let rating = numberValue(row["user_rating"]), rating > 0, rating <= 10,
                      let media = row[mediaKey] as? [String: Any] else { continue }
                let ids = extractIds(media["ids"] as? [String: Any])
                guard !ids.isEmpty else { continue }
                out.append(ViewerRatingRecord(
                    type: itemType,
                    ids: ids,
                    rating: rating,
                    ratedAt: row["user_rated_at"] as? String,
                    simklMediaType: simklType
                ))
            }
        }
        return out
    }
}

// MARK: - MDBList wire contract (`MdbListUserRatings.kt` & `MdbListUserRatingDecoder.kt`)

enum MDBListRatingsWire {
    struct Page: Sendable {
        var items: [ViewerRatingRecord]
        var nextCursor: String?
    }

    /// Upstream's `mdbListRatingPayload`: movies in `"movies"`, shows in `"shows"`, episodes in
    /// `"episodes"` when `episodeTmdbId`/`episodeTvdbId` is known and nested under `"shows"` otherwise.
    static func requestBody(media: RatingMediaReference, rating: Int?) -> Data? {
        var idsObj: [String: Any] = [:]
        if let imdb = media.id("imdb") { idsObj["imdb"] = imdb }
        if let tmdb = media.int64Id("tmdb") { idsObj["tmdb"] = tmdb }
        if let tvdb = media.int64Id("tvdb") { idsObj["tvdb"] = tvdb }
        if let trakt = media.int64Id("trakt") { idsObj["trakt"] = trakt }

        let root: [String: Any]
        if let ep = media.episode {
            var epIds: [String: Any] = [:]
            if let tmdb = ep.tmdbId { epIds["tmdb"] = tmdb }
            if let tvdb = ep.tvdbId { epIds["tvdb"] = tvdb }
            if !epIds.isEmpty {
                var item: [String: Any] = ["ids": epIds]
                if let rating { item["rating"] = rating }
                root = ["episodes": [item]]
            } else {
                guard !idsObj.isEmpty, let season = ep.season else { return nil }
                var epObj: [String: Any] = ["number": ep.number]
                if let rating { epObj["rating"] = rating }
                let seasonObj: [String: Any] = ["number": season, "episodes": [epObj]]
                let showObj: [String: Any] = ["ids": idsObj, "seasons": [seasonObj]]
                root = ["shows": [showObj]]
            }
        } else if media.kind == .movie {
            guard !idsObj.isEmpty else { return nil }
            var item: [String: Any] = ["ids": idsObj]
            if let rating { item["rating"] = rating }
            root = ["movies": [item]]
        } else {
            guard !idsObj.isEmpty else { return nil }
            var item: [String: Any] = ["ids": idsObj]
            if let rating { item["rating"] = rating }
            root = ["shows": [item]]
        }
        return try? JSONSerialization.data(withJSONObject: root)
    }

    /// Upstream's `mdbListRatingFailures`.
    static func failureCount(_ data: Data) -> Int {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return 1
        }
        var failures = 0
        if let notFound = obj["not_found"] as? [String: Any] {
            for value in notFound.values {
                if let arr = value as? [Any] {
                    failures += arr.count
                } else if let n = intValue(value) {
                    failures += n
                }
            }
        }
        if let errors = obj["errors"] as? [Any] {
            failures += errors.count
        }
        return failures
    }

    /// Upstream's `decodeMdbListUserRatings`: decodes movies, shows, seasons and episodes, prefers
    /// `rating_precise` over `rating`, requires `(0, 10]` and a `rated_at` timestamp, and skips
    /// unreadable rows.
    static func decodePage(_ data: Data) throws -> Page {
        guard let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Not a JSON object"))
        }
        let buckets: [(String, ViewerRatingRecord.ItemType)] = [
            ("movies", .movie),
            ("shows", .show),
            ("seasons", .season),
            ("episodes", .episode)
        ]
        guard buckets.contains(where: { payload[$0.0] != nil }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Missing rating buckets"))
        }

        var items: [ViewerRatingRecord] = []
        for (bucket, itemType) in buckets {
            guard let rows = payload[bucket] as? [[String: Any]] else { continue }
            for row in rows {
                if let record = decodeRow(type: itemType, row: row) {
                    items.append(record)
                }
            }
        }
        let nextCursor = (payload["pagination"] as? [String: Any])?["next_cursor"] as? String
        return Page(items: items, nextCursor: nextCursor?.nilIfBlank)
    }

    private static func decodeRow(
        type: ViewerRatingRecord.ItemType,
        row: [String: Any]
    ) -> ViewerRatingRecord? {
        let target = (row[type.rawValue] as? [String: Any]) ?? row
        let parent: [String: Any]
        switch type {
        case .movie, .show:
            parent = target
        case .season, .episode:
            guard let show = (row["show"] as? [String: Any]) ?? (target["show"] as? [String: Any]) else {
                return nil
            }
            parent = show
        }
        guard let rating = numberValue(row["rating_precise"]) ?? numberValue(row["rating"]),
              rating > 0.0, rating <= 10.0 else { return nil }
        guard let ratedAt = (row["rated_at"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ratedAt.isEmpty else { return nil }

        let season: Int?
        switch type {
        case .season: season = intValue(target["number"]) ?? intValue(target["season"])
        case .episode: season = intValue(target["season"])
        case .movie, .show: season = nil
        }
        let episode: Int? = type == .episode ? (intValue(target["number"]) ?? intValue(target["episode"])) : nil

        if type == .season || type == .episode {
            guard let season, season >= 0 else { return nil }
        }
        if type == .episode {
            guard let episode, episode >= 1 else { return nil }
        }

        let parentIds = extractIds(parent["ids"] as? [String: Any] ?? parent)
        guard !parentIds.isEmpty else { return nil }

        let epIds = type == .episode ? extractIds(target["ids"] as? [String: Any]) : [:]
        return ViewerRatingRecord(
            type: type,
            ids: parentIds,
            rating: rating,
            ratedAt: ratedAt,
            season: season,
            episode: episode,
            episodeTmdbId: epIds["tmdb"].flatMap(Int64.init) ?? epIds["tmdbid"].flatMap(Int64.init),
            episodeTvdbId: epIds["tvdb"].flatMap(Int64.init) ?? epIds["tvdbid"].flatMap(Int64.init)
        )
    }
}

// MARK: - Store (`TrackingRatings` adapted to our per-screen tracker architecture)

@Observable
@MainActor
final class ViewerRatingsStore {
    private(set) var records: [TrackingProviderId: [ViewerRatingRecord]] = [:]
    private(set) var recentOverrides: [String: Double?] = [:]
    private(set) var isLoading = false

    @ObservationIgnored private var lastLoaded: [TrackingProviderId: (accountKey: String, date: Date)] = [:]
    @ObservationIgnored private let log = Logger(subsystem: "com.nuvio.tvos", category: "ViewerRatings")

    static let refreshInterval: TimeInterval = 120

    func rating(for media: RatingMediaReference, provider: TrackingProviderId) -> Double? {
        let key = overrideKey(provider: provider, media: media)
        let stored = records[provider]?.first(where: { $0.matches(media) })?.rating
        if let override = recentOverrides[key] {
            return override
        }
        return stored
    }

    func ensureLoaded(settings: AppSettings, force: Bool = false) async {
        guard let provider = settings.effectiveRatingSource else { return }
        let key = accountKey(for: provider, tracking: settings.tracking)
        if !force, let last = lastLoaded[provider], last.accountKey == key,
           Date().timeIntervalSince(last.date) < Self.refreshInterval {
            return
        }
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let loaded: [ViewerRatingRecord]
            switch provider {
            case .trakt:
                loaded = try await fetchTraktRatings(
                    clientId: settings.tracking.traktClientId,
                    token: settings.tracking.traktAccessToken
                )
            case .simkl:
                loaded = try await fetchSimklRatings(
                    clientId: settings.tracking.simklClientId,
                    token: settings.tracking.simklAccessToken
                )
            case .mdblist:
                loaded = try await fetchMDBListRatings(token: settings.tracking.mdbListAccessToken)
            }
            records[provider] = loaded
            lastLoaded[provider] = (key, Date())
            // Clear overrides that the account now agrees with.
            for (overrideKey, overrideValue) in recentOverrides where overrideKey.hasPrefix("\(provider.rawValue):") {
                if loaded.contains(where: { overrideKey.hasSuffix($0.ids["imdb"] ?? "") && $0.rating == overrideValue }) {
                    recentOverrides.removeValue(forKey: overrideKey)
                }
            }
        } catch {
            log.warning("Failed to load \(provider.rawValue) ratings: \(error.localizedDescription)")
        }
    }

    func rate(media: RatingMediaReference, rating: Int?, settings: AppSettings) async -> Bool {
        if let rating { precondition((1...ViewerRatings.maxScore).contains(rating)) }
        guard let provider = settings.effectiveRatingSource,
              ViewerRatings.supports(media, provider: provider) else { return false }

        let saved: Bool
        do {
            switch provider {
            case .trakt:
                saved = try await writeTraktRating(
                    media: media, rating: rating,
                    clientId: settings.tracking.traktClientId,
                    token: settings.tracking.traktAccessToken
                )
            case .simkl:
                let knownType = records[.simkl]?.first(where: { $0.matches(media) })?.simklMediaType
                saved = try await writeSimklRating(
                    media: media, knownType: knownType, rating: rating,
                    clientId: settings.tracking.simklClientId,
                    token: settings.tracking.simklAccessToken
                )
            case .mdblist:
                saved = try await writeMDBListRating(
                    media: media, rating: rating,
                    token: settings.tracking.mdbListAccessToken
                )
            }
        } catch {
            log.warning("Failed to write \(provider.rawValue) rating: \(error.localizedDescription)")
            return false
        }

        if saved {
            recentOverrides[overrideKey(provider: provider, media: media)] = rating.map(Double.init)
            applyLocally(provider: provider, media: media, rating: rating)
        }
        return saved
    }

    private func applyLocally(provider: TrackingProviderId, media: RatingMediaReference, rating: Int?) {
        var list = records[provider] ?? []
        let existingType = list.first(where: { $0.matches(media) })?.simklMediaType
        list.removeAll { $0.matches(media) }
        if let rating {
            let type: ViewerRatingRecord.ItemType = if media.episode != nil {
                .episode
            } else if media.kind == .movie {
                .movie
            } else {
                .show
            }
            list.append(ViewerRatingRecord(
                type: type,
                ids: media.ids,
                rating: Double(rating),
                ratedAt: ISO8601DateFormatter().string(from: Date()),
                season: media.episode?.season,
                episode: media.episode?.number,
                episodeTmdbId: media.episode?.tmdbId,
                episodeTvdbId: media.episode?.tvdbId,
                simklMediaType: existingType
            ))
        }
        records[provider] = list
    }

    private func overrideKey(provider: TrackingProviderId, media: RatingMediaReference) -> String {
        "\(provider.rawValue):\(media.stableKey)"
    }

    private func accountKey(for provider: TrackingProviderId, tracking: TrackingSettingsStore) -> String {
        switch provider {
        case .trakt: return tracking.traktUsername.nilIfBlank ?? tracking.traktAccessToken
        case .simkl: return tracking.simklUsername.nilIfBlank ?? tracking.simklAccessToken
        case .mdblist: return tracking.mdbListUsername.nilIfBlank ?? tracking.mdbListAccessToken
        }
    }

    // MARK: Network

    private func fetchTraktRatings(clientId: String, token: String) async throws -> [ViewerRatingRecord] {
        let headers = [
            "Accept": "application/json",
            "trakt-api-version": "2",
            "trakt-api-key": clientId,
            "Authorization": "Bearer \(token)"
        ]
        var all: [ViewerRatingRecord] = []
        for bucket in ["movies", "shows", "episodes"] {
            var page = 1
            while page <= 20 {
                let url = "https://api.trakt.tv/sync/ratings/\(bucket)?page=\(page)&limit=500"
                let (data, response) = try await rawGET(url, headers: headers)
                guard (200..<300).contains(response.statusCode) else { break }
                let items = TraktRatingsWire.decodeList(data)
                all.append(contentsOf: items)
                let pageCount = Int(response.value(forHTTPHeaderField: "X-Pagination-Page-Count") ?? "") ?? 1
                if page >= pageCount || items.isEmpty { break }
                page += 1
            }
        }
        return all
    }

    private func writeTraktRating(
        media: RatingMediaReference, rating: Int?, clientId: String, token: String
    ) async throws -> Bool {
        guard let body = TraktRatingsWire.requestBody(media: media, rating: rating) else { return false }
        let path = rating == nil ? "sync/ratings/remove" : "sync/ratings"
        let headers = [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "trakt-api-version": "2",
            "trakt-api-key": clientId,
            "Authorization": "Bearer \(token)"
        ]
        let (data, response) = try await rawPOST("https://api.trakt.tv/\(path)", headers: headers, body: body)
        guard (200..<300).contains(response.statusCode) else { return false }
        return TraktRatingsWire.isWriteSuccess(removing: rating == nil, data: data)
    }

    private func fetchSimklRatings(clientId: String, token: String) async throws -> [ViewerRatingRecord] {
        let headers = [
            "Accept": "application/json",
            "simkl-api-key": clientId,
            "Authorization": "Bearer \(token)"
        ]
        let (data, response) = try await rawGET("https://api.simkl.com/sync/all-items/", headers: headers)
        guard (200..<300).contains(response.statusCode) else {
            throw StremioError.http(response.statusCode, "https://api.simkl.com/sync/all-items/")
        }
        return SimklRatingsWire.decodeAllItems(data)
    }

    private func writeSimklRating(
        media: RatingMediaReference, knownType: SimklMediaType?, rating: Int?,
        clientId: String, token: String
    ) async throws -> Bool {
        guard let body = SimklRatingsWire.requestBody(media: media, knownType: knownType, rating: rating) else {
            return false
        }
        let path = rating == nil ? "sync/ratings/remove" : "sync/ratings"
        let headers = [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "simkl-api-key": clientId,
            "Authorization": "Bearer \(token)"
        ]
        let (data, response) = try await rawPOST("https://api.simkl.com/\(path)", headers: headers, body: body)
        guard (200..<300).contains(response.statusCode) else { return false }
        return SimklRatingsWire.notFoundCount(data) == 0
    }

    private func fetchMDBListRatings(token: String) async throws -> [ViewerRatingRecord] {
        let headers = [
            "Accept": "application/json",
            "Authorization": "Bearer \(token)"
        ]
        var all: [ViewerRatingRecord] = []
        var cursor: String?
        var seen = Set<String>()
        for _ in 0..<25 {
            var url = "https://api.mdblist.com/sync/ratings"
            if let cursor, let encoded = cursor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                url += "?cursor=\(encoded)"
            }
            let (data, response) = try await rawGET(url, headers: headers)
            guard (200..<300).contains(response.statusCode) else {
                throw StremioError.http(response.statusCode, url)
            }
            let page = try MDBListRatingsWire.decodePage(data)
            all.append(contentsOf: page.items)
            guard let next = page.nextCursor, seen.insert(next).inserted else { break }
            cursor = next
        }
        return all
    }

    private func writeMDBListRating(
        media: RatingMediaReference, rating: Int?, token: String
    ) async throws -> Bool {
        guard let body = MDBListRatingsWire.requestBody(media: media, rating: rating) else { return false }
        let path = rating == nil ? "sync/ratings/remove" : "sync/ratings"
        let headers = [
            "Accept": "application/json",
            "Content-Type": "application/json",
            "Authorization": "Bearer \(token)"
        ]
        let (data, response) = try await rawPOST("https://api.mdblist.com/\(path)", headers: headers, body: body)
        guard (200..<300).contains(response.statusCode) else { return false }
        return MDBListRatingsWire.failureCount(data) == 0
    }

    private func rawGET(_ urlString: String, headers: [String: String]) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: urlString) else { throw StremioError.invalidURL(urlString) }
        var request = URLRequest(url: url)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await IntegrationHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw StremioError.http(0, urlString)
        }
        return (data, http)
    }

    private func rawPOST(
        _ urlString: String, headers: [String: String], body: Data
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: urlString) else { throw StremioError.invalidURL(urlString) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await IntegrationHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw StremioError.http(0, urlString)
        }
        return (data, http)
    }
}

// MARK: - JSON parsing helpers

private func extractIds(_ dict: [String: Any]?) -> [String: String] {
    guard let dict else { return [:] }
    var out: [String: String] = [:]
    for (rawKey, rawValue) in dict {
        let key = rawKey.lowercased()
        let canonical = key == "simkl_id" ? "simkl" : key
        guard ["imdb", "tmdb", "tmdbid", "tvdb", "tvdbid", "trakt", "mal", "simkl", "kitsu", "anidb", "anilist"]
            .contains(canonical) else { continue }
        let targetKey: String
        switch canonical {
        case "tmdbid": targetKey = "tmdb"
        case "tvdbid": targetKey = "tvdb"
        default: targetKey = canonical
        }
        if let str = rawValue as? String, let clean = str.trimmingCharacters(in: .whitespaces).nilIfBlank {
            out[targetKey] = clean
        } else if let num = rawValue as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
            let intVal = num.int64Value
            if intVal > 0 { out[targetKey] = String(intVal) }
        }
    }
    return out
}

private func numberValue(_ raw: Any?) -> Double? {
    if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
        return num.doubleValue
    }
    if let str = raw as? String {
        return Double(str.trimmingCharacters(in: .whitespaces))
    }
    return nil
}

private func intValue(_ raw: Any?) -> Int? {
    if let num = raw as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() {
        return num.intValue
    }
    if let str = raw as? String {
        return Int(str.trimmingCharacters(in: .whitespaces))
    }
    return nil
}
