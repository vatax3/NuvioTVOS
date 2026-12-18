import Foundation

// Port of upstream's episode calendar data layer (1.2.0-beta.5, PR #4945): `CalendarModels`,
// `CalendarPolicy`, `CalendarSnapshots`, `CalendarTargets`, `CalendarPremieres` and
// `EpisodeReleaseDateParser`. The rules and constants are theirs, verbatim; what differs is only
// where the inputs come from (see `CalendarTargets.compute`).

// MARK: - Models (the bytes are shared with their app through the account)

/// One episode of a followed series. Keys as upstream's `CalendarEpisode`; `title` and
/// `thumbnail` are left out when absent, as their encoder (`explicitNulls = false`) does.
struct CalendarEpisode: Codable, Hashable, Sendable {
    var videoId: String
    var season: Int
    var episode: Int
    var title: String?
    var released: String
    var thumbnail: String?

    enum CodingKeys: String, CodingKey {
        case videoId = "video_id"
        case season, episode, title, released, thumbnail
    }
}

/// A followed series' schedule, as stored here and pushed to `sync_push_calendar_series`.
struct CalendarSeries: Codable, Hashable, Sendable {
    var contentId: String
    var contentType: String
    var name: String = ""
    var poster: String?
    var background: String?
    var logo: String?
    var episodes: [CalendarEpisode] = []
    var fetchedAt: Int64
    var nextRefreshAt: Int64

    enum CodingKeys: String, CodingKey {
        case contentId = "content_id"
        case contentType = "content_type"
        case name, poster, background, logo, episodes
        case fetchedAt = "fetched_at"
        case nextRefreshAt = "next_refresh_at"
    }

    init(
        contentId: String, contentType: String, name: String = "", poster: String? = nil,
        background: String? = nil, logo: String? = nil, episodes: [CalendarEpisode] = [],
        fetchedAt: Int64, nextRefreshAt: Int64
    ) {
        self.contentId = contentId
        self.contentType = contentType
        self.name = name
        self.poster = poster
        self.background = background
        self.logo = logo
        self.episodes = episodes
        self.fetchedAt = fetchedAt
        self.nextRefreshAt = nextRefreshAt
    }

    /// Upstream's defaults: a row without a name, artwork or episodes still decodes.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contentId = try c.decode(String.self, forKey: .contentId)
        contentType = try c.decodeIfPresent(String.self, forKey: .contentType) ?? "series"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        poster = try c.decodeIfPresent(String.self, forKey: .poster)
        background = try c.decodeIfPresent(String.self, forKey: .background)
        logo = try c.decodeIfPresent(String.self, forKey: .logo)
        episodes = (try? c.decodeIfPresent([Failable<CalendarEpisode>].self, forKey: .episodes))?
            .compactMap(\.value) ?? []
        fetchedAt = try c.decode(Int64.self, forKey: .fetchedAt)
        nextRefreshAt = try c.decode(Int64.self, forKey: .nextRefreshAt)
    }
}

/// A row of `sync_pull_calendar_series`: the series plus the server's `updated_at`, the cursor.
struct CalendarRemoteSeries: Decodable, Sendable {
    var series: CalendarSeries
    var updatedAt: String

    private enum CodingKeys: String, CodingKey { case updatedAt = "updated_at" }

    init(series: CalendarSeries, updatedAt: String) {
        self.series = series
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        series = try CalendarSeries(from: decoder)
        updatedAt = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .updatedAt)
    }
}

struct CalendarRetry: Codable, Hashable, Sendable {
    var failures: Int
    var retryAt: Int64

    enum CodingKeys: String, CodingKey {
        case failures
        case retryAt = "retry_at"
    }
}

/// Everything known for one account and profile.
struct CalendarSnapshot: Codable, Hashable, Sendable {
    var series: [CalendarSeries] = []
    /// The newest `updated_at` pulled, so the next pull asks only for what changed.
    var cursor: String?
    /// Series fetched here and not yet pushed.
    var pending: Set<String> = []
    var retries: [String: CalendarRetry] = [:]
}

/// A series the calendar follows, with what is known of it before its schedule is fetched.
struct CalendarTarget: Hashable, Sendable {
    var contentId: String
    var contentType: String
    var name: String
    var poster: String?
    var background: String?
    var logo: String?
}

struct EpisodeSchedule: Hashable, Sendable {
    var name: String?
    var poster: String?
    var background: String?
    var logo: String?
    var episodes: [CalendarEpisode]
}

enum EpisodeScheduleResult: Hashable, Sendable {
    case found(EpisodeSchedule)
    /// No addon has this series: checked again in a week.
    case missing
    /// An addon failed: retried with backoff.
    case failed
}

/// `calendar_view_mode`, stored by name as upstream stores its enum.
enum CalendarViewMode: String, CaseIterable, Sendable {
    case month = "MONTH"
    case agenda = "AGENDA"
}

// MARK: - Release dates (EpisodeReleaseDateParser)

enum CalendarRelease {
    /// The exact moment an episode airs. A zoned timestamp is that instant; a local timestamp is
    /// read in the viewer's zone; a plain date, or one embedded in text, is UTC midnight.
    static func instant(_ raw: String?, zone: TimeZone = .current) -> Date? {
        guard let value = raw?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let explicit = explicitInstant(value) { return explicit }
        if let local = localDateTime(value, zone: zone) { return local }
        if let day = plainDate(value) { return day }
        if let embedded = embeddedDate(value) { return plainDate(embedded) }
        return nil
    }

    /// The calendar day an episode belongs to. A timestamp is moved into the viewer's zone; a
    /// plain date is kept as the provider gave it.
    static func localDay(_ raw: String?, zone: TimeZone = .current) -> DateComponents? {
        guard let value = raw?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if value.count == 10, let day = dayComponents(value) { return day }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        if let instant = explicitInstant(value) ?? localDateTime(value, zone: zone) {
            return calendar.dateComponents([.year, .month, .day], from: instant)
        }
        return embeddedDate(value).flatMap(dayComponents)
    }

    private static func explicitInstant(_ value: String) -> Date? {
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: value) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: value)
    }

    private static func localDateTime(_ value: String, zone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        return nil
    }

    private static func plainDate(_ value: String) -> Date? {
        guard value.count == 10, let day = dayComponents(value) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: day)
    }

    private static func dayComponents(_ value: String) -> DateComponents? {
        let parts = value.split(separator: "-")
        guard parts.count == 3, parts[0].count == 4, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        return DateComponents(year: y, month: m, day: d)
    }

    private static func embeddedDate(_ value: String) -> String? {
        guard let range = value.range(of: #"(?<!\d)\d{4}-\d{2}-\d{2}(?!\d)"#, options: .regularExpression) else { return nil }
        return String(value[range])
    }
}

// MARK: - Policy (CalendarPolicy)

enum CalendarPolicy {
    static let hourMs: Int64 = 3_600_000
    static let dayMs: Int64 = 24 * hourMs

    static let maxEpisodes = 60
    static let pastWindowMs: Int64 = 62 * dayMs
    static let staleMs: Int64 = 60 * dayMs
    static let afterAirMs: Int64 = 3 * hourMs
    static let maxWaitMs: Int64 = 7 * dayMs
    static let airingRecheckMs: Int64 = 2 * dayMs
    static let recentAirMs: Int64 = 14 * dayMs
    static let idleRecheckMs: Int64 = 14 * dayMs
    static let endedRecheckMs: Int64 = 30 * dayMs
    static let missingRecheckMs: Int64 = 7 * dayMs
    static let firstRetryMs: Int64 = 30 * 60_000
    static let maxRetryMs: Int64 = dayMs

    static func millis(_ raw: String?) -> Int64? {
        CalendarRelease.instant(raw).map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
    }

    /// The last 62 days and what is ahead, at most 60 episodes, one per season and episode,
    /// keeping at least half the room for upcoming ones.
    static func trim(_ episodes: [CalendarEpisode], nowMs: Int64) -> [CalendarEpisode] {
        let cutoff = nowMs - pastWindowMs
        var seen = Set<Int64>()
        let dated = episodes
            .compactMap { episode -> (Int64, CalendarEpisode)? in
                guard let at = millis(episode.released), at >= cutoff else { return nil }
                return (at, episode)
            }
            .enumerated()
            .sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }
            .map(\.element)
            .filter { seen.insert(Int64($0.1.season) << 32 | Int64($0.1.episode)).inserted }
        let split = dated.firstIndex { $0.0 > nowMs } ?? dated.count
        let upcoming = min(dated.count - split, max(maxEpisodes / 2, maxEpisodes - split))
        let aired = min(split, maxEpisodes - upcoming)
        return dated[(split - aired)..<(split + upcoming)].map(\.1)
    }

    static func nextRefreshAt(_ episodes: [CalendarEpisode], nowMs: Int64, hasOlderEpisodes: Bool = false) -> Int64 {
        var upcoming = Int64.max
        var latestAired = Int64.min
        for episode in episodes {
            guard let at = millis(episode.released) else { continue }
            if at > nowMs { upcoming = min(upcoming, at) } else { latestAired = max(latestAired, at) }
        }
        if upcoming != .max { return min(upcoming + afterAirMs, nowMs + maxWaitMs) }
        if latestAired >= nowMs - recentAirMs { return nowMs + airingRecheckMs }
        if latestAired != .min { return nowMs + maxWaitMs }
        return nowMs + (hasOlderEpisodes ? endedRecheckMs : idleRecheckMs)
    }

    static func retryAt(failures: Int, nowMs: Int64) -> Int64 {
        let shift = Int64(min(max(failures - 1, 0), 6))
        return nowMs + min(firstRetryMs << shift, maxRetryMs)
    }

    static func isDue(_ series: CalendarSeries?, retryAt: Int64?, nowMs: Int64) -> Bool {
        if let retryAt, retryAt > nowMs { return false }
        return series.map { $0.nextRefreshAt <= nowMs } ?? true
    }

    static func isStale(_ series: CalendarSeries, nowMs: Int64) -> Bool {
        series.fetchedAt < nowMs - staleMs
    }
}

// MARK: - Snapshots (CalendarSnapshots)

extension CalendarSnapshot {
    static let pullOverlapSeconds: TimeInterval = 120

    func withResults(_ results: [(CalendarTarget, EpisodeScheduleResult)], nowMs: Int64) -> CalendarSnapshot {
        guard !results.isEmpty else { return self }
        var order = series.map(\.contentId)
        var byId = Dictionary(series.map { ($0.contentId, $0) }, uniquingKeysWith: { a, _ in a })
        var pending = self.pending
        var retries = self.retries
        func put(_ value: CalendarSeries) {
            if byId[value.contentId] == nil { order.append(value.contentId) }
            byId[value.contentId] = value
        }
        for (target, result) in results {
            let id = target.contentId
            switch result {
            case .found(let schedule):
                let episodes = CalendarPolicy.trim(schedule.episodes, nowMs: nowMs)
                let hasOlder = episodes.isEmpty && schedule.episodes.contains { CalendarPolicy.millis($0.released) != nil }
                put(CalendarSeries(
                    contentId: id, contentType: target.contentType,
                    name: schedule.name ?? target.name,
                    poster: schedule.poster ?? target.poster,
                    background: schedule.background ?? target.background,
                    logo: schedule.logo ?? target.logo,
                    episodes: episodes, fetchedAt: nowMs,
                    nextRefreshAt: CalendarPolicy.nextRefreshAt(episodes, nowMs: nowMs, hasOlderEpisodes: hasOlder)
                ))
                pending.insert(id)
                retries[id] = nil
            case .missing:
                let existing = byId[id]
                put(CalendarSeries(
                    contentId: id, contentType: target.contentType,
                    name: existing?.name ?? target.name,
                    poster: existing?.poster ?? target.poster,
                    background: existing?.background ?? target.background,
                    logo: existing?.logo ?? target.logo,
                    episodes: existing.map { CalendarPolicy.trim($0.episodes, nowMs: nowMs) } ?? [],
                    fetchedAt: nowMs, nextRefreshAt: nowMs + CalendarPolicy.missingRecheckMs
                ))
                pending.insert(id)
                retries[id] = nil
            case .failed:
                let failures = (retries[id]?.failures ?? 0) + 1
                retries[id] = CalendarRetry(failures: failures, retryAt: CalendarPolicy.retryAt(failures: failures, nowMs: nowMs))
            }
        }
        var copy = self
        copy.series = order.compactMap { byId[$0] }
        copy.pending = pending
        copy.retries = retries
        return copy
    }

    /// A pulled row replaces ours only when it was fetched later.
    func withRemote(_ rows: [CalendarRemoteSeries]) -> CalendarSnapshot {
        guard !rows.isEmpty else { return self }
        var order = series.map(\.contentId)
        var byId = Dictionary(series.map { ($0.contentId, $0) }, uniquingKeysWith: { a, _ in a })
        var superseded = Set<String>()
        for row in rows {
            let local = byId[row.series.contentId]
            if local == nil || row.series.fetchedAt > local!.fetchedAt {
                if local == nil { order.append(row.series.contentId) }
                byId[row.series.contentId] = row.series
                superseded.insert(row.series.contentId)
            }
        }
        var copy = self
        copy.series = order.compactMap { byId[$0] }
        copy.cursor = (rows.map(\.updatedAt) + [cursor].compactMap { $0 })
            .max { (Self.cursorDate($0) ?? .distantPast) < (Self.cursorDate($1) ?? .distantPast) }
        copy.pending = pending.subtracting(superseded)
        return copy
    }

    /// Series no longer followed are kept until they go stale; retries only for followed ones.
    func pruned(trackedIds: Set<String>, nowMs: Int64) -> CalendarSnapshot {
        let kept = series.filter { trackedIds.contains($0.contentId) || !CalendarPolicy.isStale($0, nowMs: nowMs) }
        if kept.count == series.count, retries.keys.allSatisfy(trackedIds.contains) { return self }
        let keptIds = Set(kept.map(\.contentId))
        var copy = self
        copy.series = kept
        copy.pending = pending.intersection(keptIds)
        copy.retries = retries.filter { trackedIds.contains($0.key) }
        return copy
    }

    /// The cursor minus two minutes, so a row written while the last pull ran is not missed.
    static func pullSince(_ cursor: String?) -> String? {
        guard let date = cursor.flatMap(cursorDate) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date.addingTimeInterval(-pullOverlapSeconds))
    }

    static func cursorDate(_ value: String) -> Date? {
        // Postgres writes microseconds (`…00.123456+00:00`), which `ISO8601DateFormatter` refuses;
        // a cursor that fails to parse would make every pull a full one.
        let value = value.replacingOccurrences(of: #"(\.\d{3})\d+"#, with: "$1", options: .regularExpression)
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }
}

// MARK: - Premieres (CalendarPremieres)

enum CalendarPremieres {
    static let leadMs: Int64 = 7 * CalendarPolicy.dayMs
    /// Seven days since 1.2.0-beta.6 (32ddc0a45); sixty before.
    static let windowMs: Int64 = 7 * CalendarPolicy.dayMs
    static let maxCandidates = 50

    static func premiereEpisode(_ series: CalendarSeries) -> CalendarEpisode? {
        series.episodes.first { $0.season == 1 && $0.episode == 1 }
    }

    /// Whether a library series with no premiere known yet, or one premiering recently or
    /// later, needs its schedule checked.
    static func needsCheck(_ series: CalendarSeries?, nowMs: Int64) -> Bool {
        guard let series, !series.episodes.isEmpty else { return true }
        guard let premiere = premiereEpisode(series) else { return false }
        guard let releasedAt = CalendarPolicy.millis(premiere.released) else { return true }
        return releasedAt > nowMs - windowMs
    }

    /// Upstream's `videoSeriesId`: the series a progress row's video id names — `tt123` of
    /// `tt123:1:2`, `kitsu:42` of `kitsu:42:7` — so a series watched under an episode id of its own
    /// namespace still counts as started. Nil for anything else.
    static func videoSeriesId(_ videoId: String) -> String? {
        let parts = videoId.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count >= 2, !parts[0].isEmpty else { return nil }
        let first = String(parts[0])
        if first.hasPrefix("tt"), first.count > 2, first.dropFirst(2).allSatisfy(\.isNumber) { return first }
        guard parts.count >= 3, !parts[1].isEmpty,
              ["kitsu", "mal", "anilist", "anidb", "tmdb", "tvdb", "trakt", "simkl"].contains(first.lowercased())
        else { return nil }
        return "\(first):\(parts[1])"
    }

    static func releaseStartYear(_ releaseInfo: String?) -> Int? {
        guard let releaseInfo, let range = releaseInfo.range(of: #"\d{4}"#, options: .regularExpression) else { return nil }
        return Int(releaseInfo[range])
    }
}

// MARK: - Targets (CalendarTargets)

enum CalendarTargets {
    static let maxTargets = 150
    static let recentProgressMs: Int64 = 90 * CalendarPolicy.dayMs

    /// A Simkl list status, as the account reports it.
    enum SimklStatus: String {
        case watching, plantowatch, completed, dropped, hold

        var followRank: Int {
            switch self {
            case .watching: 0
            case .plantowatch: 2
            default: 3
            }
        }
    }

    struct LibrarySeries: Hashable {
        var target: CalendarTarget
        var listedAt: Date
        var simklStatus: SimklStatus?
        var releaseInfo: String?
        /// The Nuvio library's own status (`LibraryStatus`), nil for a Simkl-only show.
        var localStatus: LibraryStatus? = nil

        /// `isPausedOrDropped`: Simkl's dropped and on hold, and since 1.2.0-beta.8 (748c5aca4)
        /// the Nuvio library's.
        var isPausedOrDropped: Bool {
            simklStatus == .dropped || simklStatus == .hold
                || localStatus == .dropped || localStatus == .onHold
        }
    }

    struct Activity: Hashable {
        var target: CalendarTarget
        var at: Date
    }

    /// Upstream's `calendarTargets`, with our sources mapped onto theirs: recent watch activity
    /// (their in-progress and watched rows, both kept in our progress table) newest first, then
    /// the library — the local one and the Simkl account's shows — watching before the rest,
    /// completed shows last. Dropped and on-hold shows are left out everywhere. 150 at most, plus
    /// any past the cap that have an episode coming.
    static func compute(
        activity: [Activity],
        library: [LibrarySeries],
        now: Date,
        upcomingIds: Set<String> = [],
        limit: Int = maxTargets
    ) -> [CalendarTarget] {
        var targets: [CalendarTarget] = []
        var followed = Set<String>()
        func follow(_ target: CalendarTarget) {
            guard followed.insert(target.contentId).inserted else { return }
            targets.append(target)
        }
        let leftOut = Set(library.filter(\.isPausedOrDropped).map(\.target.contentId))
        let cutoff = now.addingTimeInterval(-Double(recentProgressMs) / 1000)
        activity
            .filter { $0.at >= cutoff && !leftOut.contains($0.target.contentId) && !$0.target.contentId.isEmpty }
            .sorted { $0.at > $1.at }
            .forEach { follow($0.target) }
        let listed = library
            .filter { !leftOut.contains($0.target.contentId) && !$0.target.contentId.isEmpty }
            .sorted { lhs, rhs in
                let l = lhs.simklStatus?.followRank ?? 1, r = rhs.simklStatus?.followRank ?? 1
                return l != r ? l < r : lhs.listedAt > rhs.listedAt
            }
        listed.filter { $0.simklStatus != .completed }.forEach { follow($0.target) }
        listed.filter { $0.simklStatus == .completed }.forEach { follow($0.target) }
        let beyond = targets.dropFirst(limit).filter { upcomingIds.contains($0.contentId) }
        return Array(targets.prefix(limit)) + beyond
    }

    /// Upstream's `calendarPremiereCandidates`: library series never started, from last year
    /// on, newest listed first, at most 50.
    static func premiereCandidates(
        library: [LibrarySeries],
        startedIds: Set<String>,
        currentYear: Int,
        limit: Int = CalendarPremieres.maxCandidates
    ) -> [CalendarTarget] {
        var seen = Set<String>()
        return library
            .filter { entry in
                guard !entry.target.contentId.isEmpty, !startedIds.contains(entry.target.contentId) else { return false }
                if let year = CalendarPremieres.releaseStartYear(entry.releaseInfo), year < currentYear - 1 { return false }
                return !entry.isPausedOrDropped
            }
            .sorted { $0.listedAt > $1.listedAt }
            .filter { seen.insert($0.target.contentId).inserted }
            .prefix(limit)
            .map(\.target)
    }
}
