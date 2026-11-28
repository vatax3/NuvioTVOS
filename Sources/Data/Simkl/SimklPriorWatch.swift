import Foundation

/// What the stored account knew about an item before this playback — upstream's
/// `priorWatchForScrobble`, `priorWatchForPlayback` and `priorWatchForMark`
/// (`SimklScrobbleReconciliation.kt`, 1.2.0-beta.4). The Ask question and the marks read it.
enum SimklPriorWatch {
    /// The item a playback or a mark names, in Simkl's terms.
    struct Target: Equatable, Sendable {
        var media: SimklSyncMedia
        var isMovie: Bool
        var season: Int?
        var episode: Int?
    }

    /// `priorWatchForPlayback`: the exact episode, or for a flat anime a number only one episode
    /// carries.
    static func forPlayback(_ target: Target, in entries: [SimklSyncEntry]) -> SimklRewatchPolicy.PriorWatch {
        guard let entry = matchingEntry(target, in: entries) else { return .none }
        let isAnime = entry.mediaType == .anime
        if target.isMovie || entry.isMovieEntry || (isAnime && target.episode == nil) {
            if entry.status == "plantowatch" { return .none }
            return .init(wasWatched: true, watchedAt: SimklTime.parse(entry.lastWatchedAt))
        }
        guard let number = target.episode else { return .none }
        let season = target.season ?? 1
        // A seasoned catalogue episode matches a flat anime row through the TVDB mapping it carries.
        let mapping = isAnime && target.season != nil ? SimklEpisodeMapping(season: target.season, episode: number) : nil
        let exact = entry.seasons.lazy.flatMap { row in row.episodes.map { (row.number, $0) } }.first { seasonNumber, item in
            if let mapping, item.tvdb?.season == mapping.season, item.tvdb?.episode == mapping.episode { return true }
            return seasonNumber == season && item.number == number
        }?.1.watchedAt
        let flat: String? = {
            guard isAnime, target.season == nil else { return nil }
            let matches = entry.seasons.flatMap(\.episodes).filter { $0.number == number }
            return matches.count == 1 ? matches[0].watchedAt : nil
        }()
        guard let watchedAt = exact ?? flat else { return .none }
        return .init(wasWatched: true, watchedAt: SimklTime.parse(watchedAt))
    }

    /// `priorWatchForMark`: the playback lookup, then — only when the account returned no episode
    /// rows at all — the `SxxEyy` summary markers. A plain add of an already watched item is dropped
    /// by the account, so a mark must know it is a repeat even then.
    static func forMark(_ target: Target, in entries: [SimklSyncEntry]) -> SimklRewatchPolicy.PriorWatch {
        let exact = forPlayback(target, in: entries)
        if exact.wasWatched { return exact }
        guard let entry = matchingEntry(target, in: entries),
              !entry.seasons.contains(where: { $0.episodes.contains { $0.watchedAt != nil } }),
              let number = target.episode
        else { return .none }
        if let season = target.season, season <= 0 { return .none }
        let watched: Bool
        if let next = summaryEpisode(entry.nextToWatch) {
            watched = (compare(target.season, number, next) ?? 0) < 0
        } else if let last = summaryEpisode(entry.lastWatched) {
            watched = (compare(target.season, number, last) ?? 1) <= 0
        } else {
            watched = false
        }
        return watched ? .init(wasWatched: true, watchedAt: SimklTime.parse(entry.lastWatchedAt)) : .none
    }

    /// `indexOfMatchingEntryLinear`: the first row naming the item, a row of the same kind first.
    static func matchingEntry(_ target: Target, in entries: [SimklSyncEntry]) -> SimklSyncEntry? {
        let matches = entries.filter { !$0.isRewatch && $0.media?.matches(target.media) == true }
        return matches.first { $0.isMovieEntry == target.isMovie } ?? matches.first
    }

    /// `S02E07` or `E7`.
    static func summaryEpisode(_ value: String?) -> (season: Int?, episode: Int)? {
        guard let value = value?.trimmingCharacters(in: .whitespaces).uppercased(), value.hasPrefix("S") || value.hasPrefix("E")
        else { return nil }
        let scanner = Scanner(string: value)
        var season: Int?
        if scanner.scanString("S") != nil {
            guard let number = scanner.scanInt() else { return nil }
            season = number
        }
        guard scanner.scanString("E") != nil, let episode = scanner.scanInt(), scanner.isAtEnd else { return nil }
        return (season, episode)
    }

    /// By season first where both name one; a season on one side only makes the comparison unusable.
    private static func compare(_ season: Int?, _ number: Int, _ marker: (season: Int?, episode: Int)) -> Int? {
        switch (season, marker.season) {
        case (nil, .some), (.some, nil): return nil
        case let (.some(lhs), .some(rhs)) where lhs != rhs: return lhs < rhs ? -1 : 1
        default: return number == marker.episode ? 0 : (number < marker.episode ? -1 : 1)
        }
    }
}
