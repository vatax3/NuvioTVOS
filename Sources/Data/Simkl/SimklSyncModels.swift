import Foundation

/// The wire shapes of a stored Simkl account — upstream's `SimklSyncModels.kt` (1.2.0-beta.4),
/// the part rewatches read: the library rows, the rewatch session rows Simkl returns beside them,
/// and the activity timestamps that say which of them changed.
///
/// Decoded leniently, as Simkl is: ids are numbers or strings, rows omit what they do not have, and
/// an empty answer is `[]` rather than an object. Encoded back with the same keys, which is how the
/// account store keeps them.

/// A Simkl id: a number in some payloads, a string in others.
struct SimklFlexibleID: Codable, Hashable, Sendable {
    let value: String

    init(_ value: String) { self.value = value }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) { self.value = value; return }
        if let value = try? container.decode(Int64.self) { self.value = String(value); return }
        if let value = try? container.decode(Double.self) {
            self.value = value.rounded() == value ? String(Int64(value)) : String(value)
            return
        }
        throw DecodingError.typeMismatch(
            String.self, .init(codingPath: decoder.codingPath, debugDescription: "Unsupported Simkl id")
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

enum SimklMediaType: String, Codable, CaseIterable, Sendable {
    case shows, movies, anime
}

struct SimklSyncMedia: Codable, Hashable, Sendable {
    var title: String?
    var year: Int?
    var ids: [String: String]

    init(title: String? = nil, year: Int? = nil, ids: [String: String] = [:]) {
        self.title = title
        self.year = year
        self.ids = ids
    }

    private enum CodingKeys: String, CodingKey { case title, year, ids }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try? container.decodeIfPresent(String.self, forKey: .title)
        year = try? container.decodeIfPresent(Int.self, forKey: .year)
        let raw = (try? container.decodeIfPresent([String: SimklFlexibleID?].self, forKey: .ids)) ?? nil
        ids = (raw ?? [:]).compactMapValues { $0?.value.trimmingCharacters(in: .whitespaces).nilIfBlank }
    }

    func id(_ key: String) -> String? { ids[key]?.nilIfBlank }

    var simklId: String? { id("simkl") ?? id("simkl_id") }

    /// The id this app keys the series on, the one Continue Watching rows carry.
    var canonicalContentId: String? { SimklClient.canonicalContentId(ids) }

    /// `matchesTarget`: the first id both sides carry decides; otherwise the title and year.
    func matches(_ target: SimklSyncMedia) -> Bool {
        for key in ["simkl", "imdb", "tmdb", "tvdb", "mal", "anidb", "anilist", "kitsu"] {
            let mine = key == "simkl" ? simklId : id(key)
            let theirs = key == "simkl" ? target.simklId : target.id(key)
            if let mine, let theirs { return mine.caseInsensitiveCompare(theirs) == .orderedSame }
        }
        guard let title = title?.trimmingCharacters(in: .whitespaces), !title.isEmpty,
              let other = target.title?.trimmingCharacters(in: .whitespaces),
              title.caseInsensitiveCompare(other) == .orderedSame
        else { return false }
        return year == nil || target.year == nil || year == target.year
    }

    /// `rewatchMatchKeys`: every id form of the series, so a card or a dismissal under any of them
    /// finds the run.
    func rewatchMatchKeys(contentId: String) -> [String] {
        var keys = [contentId]
        if let imdb = id("imdb") { keys += [imdb, "imdb:\(imdb)"] }
        for key in ["tmdb", "tvdb"] { if let value = id(key) { keys.append("\(key):\(value)") } }
        if let simkl = simklId { keys.append("simkl:\(simkl)") }
        for key in ["mal", "kitsu", "anidb", "anilist"] { if let value = id(key) { keys.append("\(key):\(value)") } }
        var seen = Set<String>()
        return keys.filter { seen.insert($0).inserted }
    }
}

struct SimklEpisodeMapping: Codable, Hashable, Sendable {
    var season: Int?
    var episode: Int?

    /// `completeOrNull`: a mapping that names both, the only kind a position can be read from.
    var complete: SimklEpisodeMapping? {
        season != nil && (episode ?? 0) > 0 ? self : nil
    }
}

struct SimklSyncEpisode: Codable, Hashable, Sendable {
    var number: Int?
    var watchedAt: String?
    var tvdb: SimklEpisodeMapping?

    init(number: Int? = nil, watchedAt: String? = nil, tvdb: SimklEpisodeMapping? = nil) {
        self.number = number
        self.watchedAt = watchedAt
        self.tvdb = tvdb
    }

    private enum CodingKeys: String, CodingKey {
        case number, tvdb
        case watchedAt = "watched_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = try? container.decodeIfPresent(Int.self, forKey: .number)
        watchedAt = try? container.decodeIfPresent(String.self, forKey: .watchedAt)
        tvdb = try? container.decodeIfPresent(SimklEpisodeMapping.self, forKey: .tvdb)
    }
}

struct SimklSyncSeason: Codable, Hashable, Sendable {
    var number: Int?
    var episodes: [SimklSyncEpisode]

    init(number: Int? = nil, episodes: [SimklSyncEpisode] = []) {
        self.number = number
        self.episodes = episodes
    }

    private enum CodingKeys: String, CodingKey { case number, episodes }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = try? container.decodeIfPresent(Int.self, forKey: .number)
        episodes = (try? container.decodeIfPresent([Failable<SimklSyncEpisode>].self, forKey: .episodes))?
            .compactMap(\.value) ?? []
    }
}

/// `SimklLibraryEntry`: a library row, or — with `isRewatch` — the rewatch sidecar row Simkl returns
/// next to the canonical one when a read asks for rewatches. The sidecar keeps its own seasons
/// with the episodes of that viewing; the canonical row never moves.
struct SimklSyncEntry: Codable, Hashable, Sendable {
    var mediaType: SimklMediaType = .shows
    var lastWatchedAt: String?
    var status: String?
    /// The summary markers, `S02E07`, read when the account sends no episode rows.
    var lastWatched: String?
    var nextToWatch: String?
    var animeType: String?
    var show: SimklSyncMedia?
    var movie: SimklSyncMedia?
    var seasons: [SimklSyncSeason] = []
    var isRewatch = false
    var rewatchId: Int64?
    var rewatchStatus: String?
    var userRating: Int?
    var userRatedAt: String?

    init(
        mediaType: SimklMediaType = .shows,
        lastWatchedAt: String? = nil,
        status: String? = nil,
        show: SimklSyncMedia? = nil,
        movie: SimklSyncMedia? = nil,
        seasons: [SimklSyncSeason] = [],
        isRewatch: Bool = false,
        rewatchId: Int64? = nil,
        rewatchStatus: String? = nil,
        userRating: Int? = nil,
        userRatedAt: String? = nil
    ) {
        self.mediaType = mediaType
        self.lastWatchedAt = lastWatchedAt
        self.status = status
        self.show = show
        self.movie = movie
        self.seasons = seasons
        self.isRewatch = isRewatch
        self.rewatchId = rewatchId
        self.rewatchStatus = rewatchStatus
        self.userRating = userRating
        self.userRatedAt = userRatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case mediaType, status, show, movie, seasons
        case lastWatchedAt = "last_watched_at"
        case animeType = "anime_type"
        case lastWatched = "last_watched"
        case nextToWatch = "next_to_watch"
        case isRewatch = "is_rewatch"
        case rewatchId = "rewatch_id"
        case rewatchStatus = "rewatch_status"
        case userRating = "user_rating"
        case userRatedAt = "user_rated_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mediaType = (try? container.decodeIfPresent(SimklMediaType.self, forKey: .mediaType)) ?? .shows
        lastWatchedAt = try? container.decodeIfPresent(String.self, forKey: .lastWatchedAt)
        status = try? container.decodeIfPresent(String.self, forKey: .status)
        animeType = try? container.decodeIfPresent(String.self, forKey: .animeType)
        lastWatched = try? container.decodeIfPresent(String.self, forKey: .lastWatched)
        nextToWatch = try? container.decodeIfPresent(String.self, forKey: .nextToWatch)
        show = try? container.decodeIfPresent(SimklSyncMedia.self, forKey: .show)
        movie = try? container.decodeIfPresent(SimklSyncMedia.self, forKey: .movie)
        seasons = (try? container.decodeIfPresent([Failable<SimklSyncSeason>].self, forKey: .seasons))?
            .compactMap(\.value) ?? []
        isRewatch = (try? container.decodeIfPresent(Bool.self, forKey: .isRewatch)) ?? false
        rewatchId = (try? container.decodeIfPresent(SimklFlexibleID.self, forKey: .rewatchId))
            .flatMap { $0.flatMap { Int64($0.value) } }
        rewatchStatus = try? container.decodeIfPresent(String.self, forKey: .rewatchStatus)
        userRating = try? container.decodeIfPresent(Int.self, forKey: .userRating)
        userRatedAt = try? container.decodeIfPresent(String.self, forKey: .userRatedAt)
    }

    var media: SimklSyncMedia? { movie ?? show }

    /// `stableKey`: the type and the most specific id, which a delta row replaces by.
    var stableKey: String? {
        guard let media else { return nil }
        if let simkl = media.simklId { return "\(mediaType.rawValue):simkl:\(simkl)" }
        for key in ["imdb", "tmdb", "tvdb", "mal", "anidb", "anilist", "kitsu"] {
            if let value = media.id(key) { return "\(mediaType.rawValue):\(key):\(value)" }
        }
        return nil
    }

    /// `isRunningRewatchSession`: the account reports this row as the session still running.
    var isRunningRewatchSession: Bool {
        rewatchStatus?.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("active") == .orderedSame
    }

    var isMovieEntry: Bool { mediaType == .movies || (mediaType == .anime && animeType == "movie") }
}

/// `SimklAllItemsResponse`: `{shows, movies, anime}`, any of them absent, or `[]` for nothing.
struct SimklAllItems: Decodable, Sendable {
    var shows: [SimklSyncEntry]?
    var movies: [SimklSyncEntry]?
    var anime: [SimklSyncEntry]?

    init(shows: [SimklSyncEntry]? = nil, movies: [SimklSyncEntry]? = nil, anime: [SimklSyncEntry]? = nil) {
        self.shows = shows
        self.movies = movies
        self.anime = anime
    }

    private enum CodingKeys: String, CodingKey { case shows, movies, anime }

    init(from decoder: Decoder) throws {
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        func rows(_ key: CodingKeys) -> [SimklSyncEntry]? {
            (try? container.decodeIfPresent([Failable<SimklSyncEntry>].self, forKey: key))?.map { $0.compactMap(\.value) }
        }
        shows = rows(.shows)
        movies = rows(.movies)
        anime = rows(.anime)
    }

    /// `entriesFor`: the rows of one type, stamped with it.
    func entries(for type: SimklMediaType) -> [SimklSyncEntry] {
        let rows: [SimklSyncEntry]?
        switch type {
        case .shows: rows = shows
        case .movies: rows = movies
        case .anime: rows = anime
        }
        return (rows ?? []).map { entry in
            var entry = entry
            entry.mediaType = type
            return entry
        }
    }

    var presentTypes: [SimklMediaType] {
        [(SimklMediaType.shows, shows), (.movies, movies), (.anime, anime)].compactMap { $0.1 == nil ? nil : $0.0 }
    }
}

/// `/sync/activities`: one timestamp per domain and list, which says what a sync must re-read.
struct SimklActivityDomain: Codable, Hashable, Sendable {
    var all: String?
    var ratedAt: String?
    var playback: String?
    var plantowatch: String?
    var watching: String?
    var completed: String?
    var hold: String?
    var dropped: String?
    var removedFromList: String?

    private enum CodingKeys: String, CodingKey {
        case all, playback, plantowatch, watching, completed, hold, dropped
        case ratedAt = "rated_at"
        case removedFromList = "removed_from_list"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value(_ key: CodingKeys) -> String? { try? container.decodeIfPresent(String.self, forKey: key) }
        all = value(.all)
        ratedAt = value(.ratedAt)
        playback = value(.playback)
        plantowatch = value(.plantowatch)
        watching = value(.watching)
        completed = value(.completed)
        hold = value(.hold)
        dropped = value(.dropped)
        removedFromList = value(.removedFromList)
    }

    /// `hasAllItemsActivityChangedFrom`.
    func listsChanged(from previous: SimklActivityDomain) -> Bool {
        ratedAt != previous.ratedAt || plantowatch != previous.plantowatch || watching != previous.watching
            || completed != previous.completed || hold != previous.hold || dropped != previous.dropped
    }
}

struct SimklActivities: Codable, Hashable, Sendable {
    var all: String?
    var tvShows = SimklActivityDomain()
    var movies = SimklActivityDomain()
    var anime = SimklActivityDomain()

    private enum CodingKeys: String, CodingKey {
        case all, movies, anime
        case tvShows = "tv_shows"
    }

    init(all: String? = nil) { self.all = all }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        all = try? container.decodeIfPresent(String.self, forKey: .all)
        tvShows = (try? container.decodeIfPresent(SimklActivityDomain.self, forKey: .tvShows)) ?? .init()
        movies = (try? container.decodeIfPresent(SimklActivityDomain.self, forKey: .movies)) ?? .init()
        anime = (try? container.decodeIfPresent(SimklActivityDomain.self, forKey: .anime)) ?? .init()
    }

    func domain(_ type: SimklMediaType) -> SimklActivityDomain {
        switch type {
        case .shows: return tvShows
        case .movies: return movies
        case .anime: return anime
        }
    }
}

/// `parseSimklUtcEpochMs`: Simkl's `2026-08-01T20:00:00Z`, with or without a fraction. Anything
/// else is nil rather than a guess.
enum SimklTime {
    private static let formatters: [ISO8601DateFormatter] = {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return [plain, fractional]
    }()

    static func parse(_ value: String?) -> Date? {
        guard let text = value?.trimmingCharacters(in: .whitespaces), text.uppercased().hasSuffix("Z") else { return nil }
        for formatter in formatters { if let date = formatter.date(from: text) { return date } }
        return nil
    }
}
