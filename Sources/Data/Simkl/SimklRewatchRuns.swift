import Foundation

/// Where a rewatch run stands: the last episode of a series the viewer rewatched — upstream's
/// `RewatchRunPosition` (1.2.0-beta.4).
///
/// Simkl keeps a rewatch in a session of its own and never moves the canonical watch position, so
/// Continue Watching would keep offering the episode finished months ago. A run at S01E02 offers
/// S01E03 instead. It is read from the account, never stored as the device's own, so it is the same
/// on every device. `matchKeys` holds every id form of the series, because a card is keyed by
/// whichever id its playback carried.
struct RewatchRunPosition: Codable, Hashable, Sendable {
    var contentId: String
    var matchKeys: [String] = []
    var seasonNumber: Int
    var episodeNumber: Int
    /// When that episode was rewatched, so a fresh run outranks an old watch position.
    var markedAt: Date

    func matches(_ candidate: String?) -> Bool {
        guard let candidate = candidate?.trimmingCharacters(in: .whitespaces), !candidate.isEmpty else { return false }
        if candidate.caseInsensitiveCompare(contentId) == .orderedSame { return true }
        return matchKeys.contains { $0.caseInsensitiveCompare(candidate) == .orderedSame }
    }
}

/// One rewatched episode, numbered as the reader asks.
struct RewatchedEpisode: Hashable, Sendable {
    var season: Int
    var episode: Int
    var watchedAt: Date?

    func isSameEpisode(as other: RewatchedEpisode) -> Bool { season == other.season && episode == other.episode }
}

/// Upstream's `SimklRewatchRuns.kt`: reading the account's rewatch sessions into runs.
///
/// Only a session the account still reports as running is read — a closed or finished one is a run
/// the viewer left. Its episodes must form a chain of consecutive numbers inside one season, and
/// the chain holding the most recently rewatched episode is the run. One series can hold sessions
/// on several Simkl items (an anime lists each season as its own), and they meet under the series
/// id, in the catalogue's season numbers.
enum SimklRewatchRuns {
    /// `deriveSimklRewatchRuns`.
    static func derive(from entries: [SimklSyncEntry]) -> [RewatchRunPosition] {
        let sessions = entries.filter { $0.isRewatch && $0.media != nil && $0.isRunningRewatchSession }
        let grouped = Dictionary(grouping: sessions) { $0.media?.canonicalContentId ?? "" }
        return grouped
            .filter { !$0.key.isEmpty }
            .compactMap { contentId, rows in run(contentId: contentId, rows: rows) }
            .sorted { $0.markedAt > $1.markedAt }
    }

    private static func run(contentId: String, rows: [SimklSyncEntry]) -> RewatchRunPosition? {
        let episodes = newestPerEpisode(rows.flatMap(catalogueEpisodes))
        guard !episodes.isEmpty else { return nil }
        let newest = episodes.max { lhs, rhs in
            let left = (lhs.watchedAt ?? .distantPast, lhs.season, lhs.episode)
            let right = (rhs.watchedAt ?? .distantPast, rhs.season, rhs.episode)
            return left < right
        }!
        guard let chain = consecutiveChains(episodes).first(where: { $0.contains { $0.isSameEpisode(as: newest) } }),
              let position = chain.max(by: { $0.episode < $1.episode })
        else { return nil }
        var keys: [String] = []
        for row in rows { keys += row.media?.rewatchMatchKeys(contentId: contentId) ?? [] }
        var seen = Set<String>()
        return RewatchRunPosition(
            contentId: contentId,
            matchKeys: keys.filter { seen.insert($0).inserted },
            seasonNumber: position.season,
            episodeNumber: position.episode,
            markedAt: newest.watchedAt ?? position.watchedAt ?? Date(timeIntervalSince1970: 0)
        )
    }

    /// Every episode a session row carries, in Simkl's own numbering, dated with the row's date
    /// when the episode has none. The write side reads these: anime is written flat to its item.
    static func sessionEpisodes(_ entry: SimklSyncEntry) -> [RewatchedEpisode] {
        rows(entry).map(\.episode)
    }

    /// `catalogueRewatchedEpisodes`: the TVDB mapping the read carries, else the row's own number.
    static func catalogueEpisodes(_ entry: SimklSyncEntry) -> [RewatchedEpisode] {
        rows(entry).map { row in
            RewatchedEpisode(
                season: row.tvdb?.season ?? row.episode.season,
                episode: row.tvdb?.episode ?? row.episode.episode,
                watchedAt: row.episode.watchedAt
            )
        }
    }

    private static func rows(_ entry: SimklSyncEntry) -> [(tvdb: SimklEpisodeMapping?, episode: RewatchedEpisode)] {
        let rowDate = SimklTime.parse(entry.lastWatchedAt)
        return entry.seasons.flatMap { season in
            season.episodes.compactMap { item -> (SimklEpisodeMapping?, RewatchedEpisode)? in
                guard let number = item.number, number > 0 else { return nil }
                return (
                    item.tvdb?.complete,
                    RewatchedEpisode(season: season.number ?? 0, episode: number, watchedAt: SimklTime.parse(item.watchedAt) ?? rowDate)
                )
            }
        }
    }

    private static func newestPerEpisode(_ episodes: [RewatchedEpisode]) -> [RewatchedEpisode] {
        Dictionary(grouping: episodes) { "\($0.season):\($0.episode)" }.values.map { same in
            same.max { ($0.watchedAt ?? .distantPast) < ($1.watchedAt ?? .distantPast) }!
        }
    }

    /// Chains of consecutive numbers, per season.
    private static func consecutiveChains(_ episodes: [RewatchedEpisode]) -> [[RewatchedEpisode]] {
        Dictionary(grouping: episodes, by: \.season).values.flatMap { seasonEpisodes -> [[RewatchedEpisode]] in
            var chains: [[RewatchedEpisode]] = []
            for episode in seasonEpisodes.sorted(by: { $0.episode < $1.episode }) {
                if let last = chains.last?.last, episode.episode == last.episode + 1 {
                    chains[chains.count - 1].append(episode)
                } else {
                    chains.append([episode])
                }
            }
            return chains
        }
    }

    /// `runningRewatchSessions`: the rows of a read worth keeping. Storing only these keeps the
    /// whole show library out of the stored sessions.
    static func running(_ entries: [SimklSyncEntry]) -> [SimklSyncEntry] {
        entries.filter { $0.isRewatch && $0.isRunningRewatchSession }
    }

    /// `mergeRewatchSessions`: a delta read carries the rows of the items that changed. Those
    /// replace what was stored for the item; items it did not mention keep theirs.
    static func merge(read: [SimklSyncEntry], stored: [SimklSyncEntry]) -> [SimklSyncEntry] {
        let changed = Set(read.compactMap(\.stableKey))
        let kept = stored.filter { !changed.contains($0.stableKey ?? "") }
        return (kept + running(read)).sorted {
            ($0.stableKey ?? "", $0.rewatchId ?? 0) < ($1.stableKey ?? "", $1.rewatchId ?? 0)
        }
    }

    /// `runningRewatchSessionsOf`: the running sessions a run stands for, on every item of its series.
    static func runningSessions(of contentId: String, in sessions: [SimklSyncEntry]) -> [SimklSyncEntry] {
        running(sessions).filter {
            $0.media?.canonicalContentId?.caseInsensitiveCompare(contentId) == .orderedSame
        }
    }

    /// `rewatchedCatalogueEpisodesOf`: what a run has covered so far, in the catalogue's numbering —
    /// what Details marks with the rewatch badge.
    static func rewatchedCatalogueEpisodes(of contentId: String, in sessions: [SimklSyncEntry]) -> Set<EpisodeNumber> {
        Set(runningSessions(of: contentId, in: sessions).flatMap(catalogueEpisodes).map { EpisodeNumber(season: $0.season, episode: $0.episode) })
    }

    struct EpisodeNumber: Hashable, Sendable {
        var season: Int
        var episode: Int
    }

    /// `activeRewatchSessionId`: the running session a write of this item joins, the most recently
    /// watched. Simkl asks for it to be pinned on every write after the one that opened it.
    static func activeSessionId(for target: SimklSyncMedia, in sessions: [SimklSyncEntry]) -> Int64? {
        running(sessions)
            .filter { $0.media?.matches(target) == true }
            .max { (SimklTime.parse($0.lastWatchedAt) ?? .distantPast) < (SimklTime.parse($1.lastWatchedAt) ?? .distantPast) }?
            .rewatchId
    }

    /// `activeRewatchSessionIdForEpisode`: the running session that actually holds this episode, for a
    /// removal, which must name the session the episode was rewatched in. A known season is matched
    /// exactly, in either numbering; without one, the number alone decides.
    static func activeSessionId(for target: SimklSyncMedia, season: Int?, episode: Int, in sessions: [SimklSyncEntry]) -> Int64? {
        running(sessions)
            .filter { $0.media?.matches(target) == true }
            .filter { entry in
                sessionEpisodes(entry).contains { $0.episode == episode && (season == nil || $0.season == season) }
                    || (season != nil && catalogueEpisodes(entry).contains { $0.season == season && $0.episode == episode })
            }
            .max { (SimklTime.parse($0.lastWatchedAt) ?? .distantPast) < (SimklTime.parse($1.lastWatchedAt) ?? .distantPast) }?
            .rewatchId
    }

    /// `rewatchSessionEnded`: a read shows the session a write was pinned to as no longer running.
    static func sessionEnded(_ rewatchId: Int64, in entries: [SimklSyncEntry]) -> Bool {
        entries.contains {
            $0.isRewatch && $0.rewatchId == rewatchId && $0.rewatchStatus?.nilIfBlank != nil && !$0.isRunningRewatchSession
        }
    }

    /// `markContinuesRunningRewatch`: the account can report a watched title with counts and no
    /// episode rows, so the exact prior-watch lookup misses. The run position is then the only
    /// history left: a mark of the episode right after it, or of one the session already holds, is
    /// the run's own step and travels as a rewatch. Read only when there are no episode rows at all.
    static func markContinuesRunning(_ target: SimklPriorWatch.Target, contentId: String?, snapshot: SimklSyncSnapshot) -> Bool {
        guard let number = target.episode,
              let entry = SimklPriorWatch.matchingEntry(target, in: snapshot.entries),
              !entry.seasons.contains(where: { $0.episodes.contains { $0.watchedAt != nil } }),
              let run = snapshot.rewatchRuns.first(where: { $0.matches(contentId) || $0.matches(target.media.canonicalContentId) })
        else { return false }
        if rewatchedCatalogueEpisodes(of: run.contentId, in: snapshot.rewatchSessions)
            .contains(EpisodeNumber(season: target.season ?? 0, episode: number)) {
            return true
        }
        if run.seasonNumber == 0 { return (target.season ?? 0) == 0 && number == run.episodeNumber + 1 }
        guard let season = target.season else { return false }
        // A season boundary is not a step the run can know without the episode list.
        return season == run.seasonNumber && number == run.episodeNumber + 1
    }

    /// `RewatchPlayAction`: what the detail Play button does with an open run.
    enum PlayAction: Equatable { case keep, advance, reject }

    /// `playActionFor`, read from the latest finished mark. Newer than the run and on the run's next
    /// step, the mark is the rewatch just made and the run advances; past that step, the run stops
    /// deciding; inside the run, older, or a run with no date, the run stays.
    static func playAction(
        run: RewatchRunPosition,
        expectedNext: (season: Int, episode: Int)?,
        latestMark: (season: Int, episode: Int)?,
        latestMarkedAt: Date
    ) -> PlayAction {
        guard let next = expectedNext else { return .reject }
        guard let mark = latestMark else { return .keep }
        guard run.markedAt.timeIntervalSince1970 > 0, latestMarkedAt > run.markedAt else { return .keep }
        if (mark.season, mark.episode) > (next.season, next.episode) { return .reject }
        return mark == next ? .advance : .keep
    }

    /// `nextEpisodeAfterRun`: the first offerable episode after a position, in season order.
    static func episode<T>(after position: (season: Int, episode: Int), in episodes: [T], numbers: (T) -> (season: Int, episode: Int)?) -> T? {
        episodes
            .compactMap { video in numbers(video).map { (video, $0) } }
            .sorted { $0.1 < $1.1 }
            .first { $0.1 > position }?
            .0
    }
}
