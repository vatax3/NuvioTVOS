import Foundation
import Observation
import UIKit

// MARK: - Records

/// Playback position for one video (a movie, or one episode of a series).
struct WatchProgress: Codable, Hashable, Identifiable {
    var contentId: String
    var contentType: String
    var videoId: String
    var season: Int?
    var episode: Int?
    var positionSeconds: Double
    var durationSeconds: Double
    var updatedAt: Date
    /// A tracker's resume point, which says how far into the title the viewer got and nothing
    /// about this file: the player starts it at 0 and seeks to `fraction` of the stream's own
    /// duration once that is known (upstream's `isPercentOnlyResume`, 1.2.0-beta.6). Nil on every
    /// row this device or account sync wrote, which carry real positions.
    var percentOnly: Bool? = nil

    /// The nominal duration of a row that came with a percentage and no runtime, so `fraction`
    /// is exact.
    static let percentScale: Double = 100

    var id: String { videoId }

    /// A percent-only row with no runtime at all, whose duration says nothing about time left.
    var hasNominalDuration: Bool { percentOnly == true && durationSeconds == Self.percentScale }

    var fraction: Double {
        guard durationSeconds > 0 else { return 0 }
        return min(1, max(0, positionSeconds / durationSeconds))
    }

    func isFinished(threshold: Double) -> Bool { fraction >= threshold }

    /// Any saved position short of the watched threshold. The single rule for "started": the
    /// player resumes from any position, so Continue Watching, *Resume* and *Play*'s next-up
    /// anchor have to agree with it. They used three floors (1%, 1%, 2%), so a title could sit on
    /// the rail while *Play* ignored it, or show *Resume* on a film the player would restart.
    /// Upstream dropped its own start threshold for the same reason in 1.1.0-beta.11.
    func isInProgress(threshold: Double) -> Bool {
        positionSeconds > 0 && !isFinished(threshold: threshold)
    }

    var remainingSeconds: Double { max(0, durationSeconds - positionSeconds) }

    /// "12 min left", or the near-the-end form when there is less than a minute of it.
    ///
    /// Shared by the Continue Watching card and the sources screen. It lived on the card as a
    /// hard-coded English string — the one place a viewer reads a time and the only line of the
    /// rail that `Scripts/check-localisation-keys.sh` could not see, because an interpolation is
    /// not a key.
    var remainingLabel: String {
        // Upstream's `cw_percent_watched` for a row with no duration (`formatContinueWatchingProgressLabel`):
        // the nominal one made every such row read "Almost done", whatever its percentage.
        if hasNominalDuration {
            return L10n.format(
                "card.percent_watched", fallback: "%@%% watched", "\(min(100, max(1, Int((fraction * 100).rounded()))))"
            )
        }
        let remaining = Int(remainingSeconds / 60)
        guard remaining > 0 else { return L10n.text("card.almost_done", fallback: "Almost done") }
        return L10n.format("card.remaining_minutes", fallback: "%@ min left", "\(remaining)")
    }
}

/// An entry the user explicitly saved to their library.
struct SavedLibraryItem: Codable, Hashable, Identifiable {
    var preview: MetaPreview
    var addedAt: Date
    /// Where the title stands (`LibraryStatus`), nil for an item saved before statuses existed —
    /// read as Plan to Watch, as upstream's `effectiveStatus` reads it.
    var status: LibraryStatus? = nil
    /// When `status` was last set, in milliseconds since 1970: the unit `status_updated_at`
    /// travels in, and the one the newer-status-wins comparison is made in on both sides.
    var statusUpdatedAt: Int64? = nil
    var id: String { preview.rowKey }
}

enum ContinueWatchingSelection: Equatable {
    case details(MetaPreview)
    case streams(StreamRequest)
}

/// A resolved Continue Watching row entry — a saved position plus the artwork to draw it.
struct ContinueWatchingEntry: Identifiable, Hashable {
    var progress: WatchProgress
    var preview: MetaPreview
    var episodeTitle: String?
    /// Episode still, when one was cached and the viewer wants thumbnails in the rail.
    var episodeThumbnail: String?
    /// True when the row points at an episode the viewer has not started — the case the
    /// "blur next up" preference is about.
    var isNextUp: Bool = false
    /// The offered episode's air date, for a projected Next Up row. It decides whether the card
    /// may be marked watched: an episode that has not aired cannot have been seen.
    var episodeReleased: Date?
    /// The card follows an open Simkl rewatch run (`RewatchRunPosition`) rather than the series'
    /// own watch position, so removing it closes the run.
    var rewatchRun: RewatchRunPosition?
    var id: String { progress.videoId }

    /// A next-up episode that has not aired yet — what "Details for Upcoming Only" sends to the
    /// details page.
    var isUpcoming: Bool { isUpcoming(now: Date()) }

    func isUpcoming(now: Date) -> Bool {
        episodeReleased.map { $0 > now } ?? false
    }

    /// Upstream's `sortTimestamp`: when the row was last watched — except a next-up episode that
    /// aired after that and within the last 60 days (their `isReleaseAlert`), which sorts by its
    /// release, so a new episode of a show set aside brings the show forward.
    func sortTimestamp(now: Date) -> Date {
        let lastWatched = progress.updatedAt
        guard let released = episodeReleased, released <= now, released > lastWatched,
              now.timeIntervalSince(released) < 60 * 86_400
        else { return lastWatched }
        return released
    }

    /// The source list for this card's episode, or the film — what selecting a card opens by
    /// default, to pick a source or resume.
    func streamRequest(nextUpVideoId: String?) -> StreamRequest {
        StreamRequest(
            videoId: progress.videoId,
            contentType: progress.contentType,
            title: preview.name,
            contentId: progress.contentId,
            contentName: preview.name,
            poster: preview.poster,
            backdrop: episodeThumbnail ?? preview.backdropUrl,
            logo: preview.logo,
            season: progress.season,
            episode: progress.episode,
            episodeName: nil,
            year: preview.releaseInfo,
            runtime: nil,
            imdbId: preview.imdbId,
            nextUpVideoId: nextUpVideoId
        )
    }

    /// The episode a long press on this card marks watched, or nil for a film.
    var markableEpisode: PosterOptionsRequest.Episode? {
        guard let season = progress.season, let episode = progress.episode else { return nil }
        return .init(
            videoId: progress.videoId, season: season, episode: episode,
            hasAired: episodeReleased.map { $0 <= Date() } ?? true
        )
    }
}

// MARK: - Store

@Observable
@MainActor
final class LibraryStore {
    private(set) var progress: [String: WatchProgress] = [:]
    private(set) var library: [SavedLibraryItem] = []
    /// Artwork cache so Continue Watching can render without refetching every meta.
    private(set) var previewCache: [String: MetaPreview] = [:]
    private(set) var episodeThumbnails: [String: String] = [:]
    /// Library rows removed on this device but not yet deleted on the account. Without these a
    /// removal would simply be re-adopted from the remote snapshot on the next sync.
    private(set) var pendingLibraryDeletions: [String] = []
    /// The same, for watch progress, keyed by video id — which is what the account's delete RPC
    /// takes. Progress rows are removed by two viewer actions, not one: taking a title out of
    /// Continue Watching, and marking something unwatched. Both wrote only locally, so the next
    /// sync pulled the row back and silently undid them.
    private(set) var pendingProgressDeletions: [String] = []
    /// Bumped on every write of progress or the library: what the status automation waits on
    /// (`applyAutomaticStatuses`), as upstream's collects both flows.
    private(set) var activityRevision = 0

    private let progressFile = JSONFileStore<[String: WatchProgress]>(filename: "watch-progress.json")
    private let libraryFile = JSONFileStore<[SavedLibraryItem]>(filename: "library.json")
    private let previewFile = JSONFileStore<[String: MetaPreview]>(filename: "preview-cache.json")
    private let thumbnailFile = JSONFileStore<[String: String]>(filename: "episode-thumbnails.json")
    /// Both deletion queues are durable: a purged queue silently resurrects exactly the rows it
    /// was holding, which is the bug they exist to prevent.
    ///
    /// The library one was left purgeable in 1.0.36 because flipping it would have stranded any
    /// queue already written to Caches — `JSONFileStore`'s own migration only reads the
    /// pre-split Application Support path. `migrateDeletionQueue()` is that missing read, so the
    /// note deferring this is now paid off rather than repeated.
    private let deletionFile = JSONFileStore<[String]>(
        filename: "library-deletions.json", durability: .critical
    )
    /// Where the library queue used to live, read once so a pending removal survives the upgrade.
    private let legacyDeletionFile = JSONFileStore<[String]>(filename: "library-deletions.json")
    private let progressDeletionFile = JSONFileStore<[String]>(
        filename: "progress-deletions.json", durability: .critical
    )

    // MARK: Surviving a storage reclaim

    /// The viewer's saved titles, reduced to what cannot be fetched again.
    ///
    /// `library.json` above lives in Caches and holds whole previews. That is the right place for
    /// artwork and the wrong one for the fact that a title was saved at all: tvOS may reclaim it,
    /// and a viewer with no Nuvio account has nothing to rebuild it from. See `LibraryEntryRef`.
    private let libraryIdentityFile = JSONFileStore<[LibraryEntryRef]>(
        filename: "library-identity.json", durability: .critical
    )
    /// Resume points, which are what a viewer notices vanishing. **Unfinished rows only** — the
    /// watched marks are the bulk of this store and would not fit the durable budget, and losing
    /// one costs a tick on an episode rather than a place in a film.
    private let resumeIdentityFile = JSONFileStore<[WatchProgress]>(
        filename: "resume-points.json", durability: .critical
    )
    private let episodeFile = JSONFileStore<[String: [SeriesEpisodeRef]]>(filename: "series-episodes.json")

    /// Episode lists per series, so Next Up can name the episode that follows one just
    /// finished without an addon round trip on the first frame of Home.
    private(set) var seriesEpisodes: [String: [SeriesEpisodeRef]] = [:]

    init() {
        progress = progressFile.load() ?? [:]
        library = libraryFile.load() ?? []
        previewCache = previewFile.load() ?? [:]
        episodeThumbnails = thumbnailFile.load() ?? [:]
        seriesEpisodes = episodeFile.load() ?? [:]
        pendingLibraryDeletions = deletionFile.load() ?? []
        pendingProgressDeletions = progressDeletionFile.load() ?? []
        migrateDeletionQueue()
        restoreFromDurableCopies()
        refreshTopShelf()
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushProgress() }
        }
    }

    // MARK: Progress

    func progress(forVideoId videoId: String) -> WatchProgress? { progress[videoId] }

    func record(
        contentId: String,
        contentType: String,
        videoId: String,
        season: Int?,
        episode: Int?,
        position: Double,
        duration: Double,
        preview: MetaPreview?
    ) {
        guard duration > 0 else { return }
        let isNewRow = progress[videoId] == nil
        progress[videoId] = WatchProgress(
            contentId: contentId,
            contentType: contentType,
            videoId: videoId,
            season: season,
            episode: episode,
            positionSeconds: position,
            durationSeconds: duration,
            updatedAt: Date()
        )
        if let preview { previewCache["\(contentType)|\(contentId)"] = preview }
        cancelProgressDeletion(videoId)
        // The player reports every five seconds, and each write re-encodes every row and
        // rebuilds the Top Shelf. Coalesced: the in-memory row is current at once (sync pushes
        // from it), the disk catches up within `progressWriteInterval`, and leaving the app
        // flushes it. A row that did not exist is written at once: a resume point that is new is
        // the one a viewer would notice losing.
        if isNewRow { persistProgress() } else { scheduleProgressWrite() }
    }

    /// How long a playback tick may sit in memory before it reaches disk.
    static let progressWriteInterval: Duration = .seconds(30)
    @ObservationIgnored private var pendingProgressWrite: Task<Void, Never>?
    @ObservationIgnored private var backgroundObserver: NSObjectProtocol?

    private func scheduleProgressWrite() {
        guard pendingProgressWrite == nil else { return }
        // Holds the store strongly on purpose: a profile switch releases this store, and the
        // write must still land in the files of the profile that watched.
        pendingProgressWrite = Task { @MainActor [self] in
            try? await Task.sleep(for: Self.progressWriteInterval)
            guard !Task.isCancelled else { return }
            pendingProgressWrite = nil
            persistProgress()
        }
    }

    /// Writes a pending playback tick now. Called on leaving the app, where a suspended process
    /// may never run the timer.
    func flushProgress() {
        guard pendingProgressWrite != nil else { return }
        persistProgress()
    }

    func clearProgress(videoId: String) {
        guard progress.removeValue(forKey: videoId) != nil else { return }
        recordProgressDeletion([videoId])
        persistProgress()
    }

    func clearProgress(contentId: String) {
        let removed = progress.values.filter { $0.contentId == contentId }.map(\.videoId)
        guard !removed.isEmpty else { return }
        progress = progress.filter { $0.value.contentId != contentId }
        recordProgressDeletion(removed)
        persistProgress()
    }

    func markWatched(contentId: String, contentType: String, videoId: String, season: Int?, episode: Int?, duration: Double) {
        progress[videoId] = WatchProgress(
            contentId: contentId, contentType: contentType, videoId: videoId,
            season: season, episode: episode,
            positionSeconds: max(duration, 1), durationSeconds: max(duration, 1),
            updatedAt: Date()
        )
        cancelProgressDeletion(videoId)
        persistProgress()
    }

    func isWatched(videoId: String, threshold: Double) -> Bool {
        progress[videoId]?.isFinished(threshold: threshold) ?? false
    }

    /// A title as one card shows it — upstream's `movieWatchedStatus` (1.2.0-beta.4). A film, or any
    /// one-video type, is watched when its own id is. A series is when every aired episode is;
    /// upstream reads that from the episode lists its Continue Watching pipeline fetched, and
    /// here from the episodes cached for the series, so one never opened on this device has no
    /// badge rather than a guessed one. The poster menu's watched row reads the same answer.
    func isTitleWatched(_ preview: MetaPreview, threshold: Double) -> Bool {
        guard !preview.isWatchedAsOneItem else { return isWatched(videoId: preview.id, threshold: threshold) }
        let aired = SeriesWatchedWalk.episodesToMark(in: seriesEpisodes[preview.id] ?? [])
        guard !aired.isEmpty else { return false }
        return aired.allSatisfy { isWatched(videoId: $0.videoId, threshold: threshold) }
    }

    /// The next moment Continue Watching changes on its own: the soonest release, after `now`,
    /// of an episode of a series the viewer has watched. An unaired next episode is either shown
    /// as upcoming or left out, and its airing changes the rail with nothing else changing.
    func nextContinueWatchingRelease(after now: Date = Date()) -> Date? {
        let seriesIds = Set(progress.values.filter { $0.season != nil }.map(\.contentId))
        return seriesIds
            .flatMap { seriesEpisodes[$0] ?? [] }
            .compactMap(\.released)
            .filter { $0 > now }
            .min()
    }

    /// What selecting a Continue Watching card opens, per the viewer's "On Select".
    func selectionTarget(
        for entry: ContinueWatchingEntry,
        action: ContinueWatchingClickAction
    ) -> ContinueWatchingSelection {
        if action.opensDetails(isUpcoming: entry.isUpcoming) { return .details(entry.preview) }
        // The episode after this one, so the player can chain into it as from the details page.
        let nextUp = entry.progress.season.flatMap { season in
            entry.progress.episode.flatMap { episode in
                (seriesEpisodes[entry.progress.contentId] ?? [])
                    .sorted { $0.order < $1.order }
                    .first { $0.order > season * 10_000 + episode }?
                    .videoId
            }
        }
        return .streams(entry.streamRequest(nextUpVideoId: nextUp))
    }

    /// Continue Watching rail contents: in-flight items, finished ones dropped, ordered by the
    /// viewer's `continue_watching_sort_mode`.
    ///
    /// `withinDays` is the viewer's cap from Tracking settings. A row you abandoned eight months
    /// ago is not something you are in the middle of, and leaving it there pushes what you *are*
    /// watching off the end of the rail. Zero or less means no cap.
    func continueWatching(
        threshold: Double,
        sort: ContinueWatchingSortMode = .default,
        withinDays: Int = 0,
        nextUp: NextUpOptions = NextUpOptions(),
        premieres: [ContinueWatchingEntry] = []
    ) -> [ContinueWatchingEntry] {
        let cutoff = Self.cutoffDate(withinDays: withinDays)
        let unfinished = progress.values
            .filter { $0.isInProgress(threshold: threshold) }
            .filter { item in cutoff.map { item.updatedAt >= $0 } ?? true }
            .sorted { $0.updatedAt > $1.updatedAt }

        // Finished episodes by series, so a resume overtaken by later finishes stops speaking for
        // its series and Next Up can offer what comes after them. See `StaleResume`.
        var completions: [String: [StaleResume.Completion]] = [:]
        for item in progress.values where item.isFinished(threshold: threshold) {
            guard let season = item.season, let episode = item.episode else { continue }
            completions[item.contentId, default: []].append(
                .init(season: season, episode: episode, completedAt: item.updatedAt)
            )
        }

        // One row per title — the most recent episode represents the whole series.
        var seenContent = Set<String>()
        var entries: [ContinueWatchingEntry] = []
        for item in unfinished {
            if item.season != nil, !StaleResume.isActive(
                item, completions: completions[item.contentId] ?? [], fromFurthest: nextUp.fromFurthestEpisode
            ) { continue }
            let contentKey = "\(item.contentType)|\(item.contentId)"
            guard !seenContent.contains(contentKey) else { continue }
            seenContent.insert(contentKey)
            guard let preview = previewCache[contentKey] else { continue }
            let episodeTitle: String? = {
                guard let season = item.season, let episode = item.episode else { return nil }
                return String(format: "S%02dE%02d", season, episode)
            }()
            entries.append(ContinueWatchingEntry(
                progress: item,
                preview: preview,
                episodeTitle: episodeTitle,
                episodeThumbnail: episodeThumbnails[item.videoId],
                // Below 2% the viewer effectively never saw the episode, so the still is a
                // spoiler for what the blur preference calls "next up".
                isNextUp: item.fraction < 0.02
            ))
        }
        entries += projectedNextUp(
            threshold: threshold, cutoff: cutoff, excluding: seenContent, options: nextUp
        )
        // Upstream's `applyLibraryPremieres`: a library series' premiere joins only when the
        // series is not already on the rail — by id, by the series id its episode ids carry, or
        // by name across id namespaces (32ddc0a45).
        entries += premieres.filter { nextUp.isEnabled && !PremiereMatching.isShown($0, among: entries) }
        // `seenContent` only dedupes ids that are literally equal. Two addons keying the same
        // show differently get past it, and the rail shows one series twice, each row offering a
        // different next episode. See `SeriesIdentity`.
        entries = SeriesIdentity.deduplicated(
            entries,
            contentId: { $0.progress.contentId },
            imdbId: { $0.preview.imdbId },
            activity: { $0.progress.updatedAt }
        )
        return sorted(entries, by: sort)
    }

    /// Series whose latest episode is finished, offered their next one.
    ///
    /// Without this the rail only ever holds half-watched episodes, so finishing one removes
    /// the series from Home entirely and the viewer has to go and find the next episode
    /// themselves. See `NextUpProjection`.
    private func projectedNextUp(
        threshold: Double,
        cutoff: Date?,
        excluding represented: Set<String>,
        options: NextUpOptions
    ) -> [ContinueWatchingEntry] {
        guard options.isEnabled else { return [] }

        // Every finished episode, by series, newest activity first.
        var watchedBySeries: [String: [(progress: WatchProgress, episode: SeriesEpisodeRef)]] = [:]
        for item in progress.values where item.isFinished(threshold: threshold) {
            guard item.season != nil, item.episode != nil else { continue }
            guard let episodes = seriesEpisodes[item.contentId] else { continue }
            guard let episode = episodes.first(where: { $0.videoId == item.videoId }) else { continue }
            watchedBySeries[item.contentId, default: []].append((item, episode))
        }

        // Upstream's `applyRewatchRunPositions`: while a series' rewatch run is newer than its own
        // watch position, the run decides — a run at S01E02 offers S01E03. Simkl never moves the
        // canonical position, so without this the row keeps offering the episode after the old one.
        // A run is matched by any id form of the series (the card may carry the IMDb id).
        func run(for contentId: String) -> RewatchRunPosition? {
            let imdb = previewCache["series|\(contentId)"]?.imdbId
            return rewatchRuns
                .filter { $0.matches(contentId) || $0.matches(imdb) }
                .max { $0.markedAt < $1.markedAt }
        }

        var entries: [ContinueWatchingEntry] = []
        func offer(
            contentId: String, lastWatched: Date, anchor: (season: Int, episode: Int)?,
            run: RewatchRunPosition?, contentType: String
        ) {
            let key = "series|\(contentId)"
            guard !represented.contains(key), let preview = previewCache[key] else { return }
            // A run wins over a dismissal of its series (`withoutLiveRewatchDismissals`): the
            // dismissal was of the old card, and the account reports this run as running.
            if run == nil, NextUpDismissal.isDismissed(contentId: contentId, keys: options.dismissedKeys) { return }
            // The rail's own cap applies to the activity that seeded the row, not to the
            // episode being offered — which has no timestamp of its own.
            if let cutoff, lastWatched < cutoff { return }
            guard let next = NextUpProjection.next(
                in: seriesEpisodes[contentId] ?? [],
                // Every episode of a rewatch is already watched, so a run steps past its own
                // position regardless.
                isWatched: { [weak self] videoId in
                    run == nil && (self?.progress[videoId]?.isFinished(threshold: threshold) ?? false)
                },
                after: anchor,
                allowsUnaired: options.allowsUnaired
            ) else { return }
            entries.append(ContinueWatchingEntry(
                progress: WatchProgress(
                    contentId: contentId,
                    contentType: contentType,
                    videoId: next.videoId,
                    season: next.season,
                    episode: next.episode,
                    // Nothing watched of it yet, which is exactly what the card should draw.
                    positionSeconds: 0,
                    durationSeconds: 0,
                    // The series sorts by when it was last watched, not by an episode that has
                    // never been opened.
                    updatedAt: lastWatched
                ),
                preview: preview,
                episodeTitle: String(format: "S%02dE%02d", next.season, next.episode),
                episodeThumbnail: next.thumbnail ?? episodeThumbnails[next.videoId],
                isNextUp: true,
                episodeReleased: next.released,
                rewatchRun: run
            ))
        }

        var seriesWithRuns = Set<String>()
        for (contentId, watched) in watchedBySeries {
            let lastWatched = watched.map(\.progress.updatedAt).max() ?? .distantPast
            if let run = run(for: contentId), run.markedAt >= lastWatched {
                seriesWithRuns.insert(run.contentId)
                offer(contentId: contentId, lastWatched: run.markedAt, anchor: (run.seasonNumber, run.episodeNumber), run: run, contentType: watched.first?.progress.contentType ?? "series")
                continue
            }
            if let run = run(for: contentId) { seriesWithRuns.insert(run.contentId) }
            offer(
                contentId: contentId,
                lastWatched: lastWatched,
                anchor: NextUpProjection.anchor(
                    watched: watched.map { ($0.episode, $0.progress.updatedAt) },
                    fromFurthest: options.fromFurthestEpisode
                ),
                run: nil,
                contentType: watched.first?.progress.contentType ?? "series"
            )
        }
        // A run can be the only reason its series belongs in the row: with Simkl owning the
        // history there may be no finished episode here. Offered from the run, when this device
        // has the series' episodes and card cached.
        for run in rewatchRuns where !seriesWithRuns.contains(run.contentId) {
            guard let contentId = seriesEpisodes.keys.first(where: { run.matches($0) || run.matches(previewCache["series|\($0)"]?.imdbId) })
            else { continue }
            seriesWithRuns.insert(run.contentId)
            offer(contentId: contentId, lastWatched: run.markedAt, anchor: (run.seasonNumber, run.episodeNumber), run: run, contentType: "series")
        }
        return entries
    }

    /// Split out so the cap can be tested without building a store, and so "no cap" has exactly
    /// one definition rather than one per caller.
    nonisolated static func cutoffDate(withinDays days: Int, now: Date = Date()) -> Date? {
        guard days > 0 else { return nil }
        return now.addingTimeInterval(-Double(days) * 86_400)
    }

    private func sorted(
        _ entries: [ContinueWatchingEntry],
        by mode: ContinueWatchingSortMode
    ) -> [ContinueWatchingEntry] {
        Self.sortContinueWatching(entries, by: mode)
    }

    /// Port of upstream's `sortContinueWatchingItems`.
    ///
    /// `DEFAULT` and `SPLIT_UPCOMING` order everything by `sortTimestamp`, newest first.
    /// `STREAMING_STYLE` puts released items first in that order, then episodes that have not
    /// aired, soonest first. Stable, as Kotlin's sorts are: equal keys keep the rail's order.
    nonisolated static func sortContinueWatching(
        _ entries: [ContinueWatchingEntry],
        by mode: ContinueWatchingSortMode,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [ContinueWatchingEntry] {
        func byRecency(_ items: [ContinueWatchingEntry]) -> [ContinueWatchingEntry] {
            stableSorted(items) { $0.sortTimestamp(now: now) > $1.sortTimestamp(now: now) }
        }
        switch mode {
        case .default, .splitUpcoming:
            return byRecency(entries)
        case .streamingStyle:
            let released = entries.filter { !$0.isUpcoming(now: now) }
            let unreleased = entries.filter { $0.isUpcoming(now: now) }
            return byRecency(released) + upcomingOrder(unreleased, calendar: calendar)
        }
    }

    /// Port of upstream's `splitUpcomingItems`: for `SPLIT_UPCOMING`, next-up episodes that have
    /// not aired leave the rail for a row of their own, soonest first. Other modes keep one rail.
    nonisolated static func splitUpcoming(
        _ entries: [ContinueWatchingEntry],
        mode: ContinueWatchingSortMode,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (main: [ContinueWatchingEntry], upcoming: [ContinueWatchingEntry]) {
        guard mode == .splitUpcoming else { return (entries, []) }
        let upcoming = entries.filter { $0.isUpcoming(now: now) }
        return (entries.filter { !$0.isUpcoming(now: now) }, upcomingOrder(upcoming, calendar: calendar))
    }

    /// Upstream's `upcomingReleaseComparator`: by release day, then by release time, unknown
    /// dates last. Adaptation: the episode cache keeps a `Date`, not the string the addon sent,
    /// so a date-only release is not told apart from one at midnight UTC, which upstream sorts
    /// after a timed release on the same day.
    nonisolated private static func upcomingOrder(
        _ entries: [ContinueWatchingEntry],
        calendar: Calendar
    ) -> [ContinueWatchingEntry] {
        stableSorted(entries) { lhs, rhs in
            switch (lhs.episodeReleased, rhs.episodeReleased) {
            case (nil, _): return false
            case (_, nil): return true
            case let (left?, right?):
                let leftDay = calendar.startOfDay(for: left)
                let rightDay = calendar.startOfDay(for: right)
                return leftDay != rightDay ? leftDay < rightDay : left < right
            }
        }
    }

    nonisolated private static func stableSorted<T>(
        _ items: [T], by areInIncreasingOrder: (T, T) -> Bool
    ) -> [T] {
        items.enumerated().sorted { lhs, rhs in
            if areInIncreasingOrder(lhs.element, rhs.element) { return true }
            if areInIncreasingOrder(rhs.element, lhs.element) { return false }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// Remembers a series' episode list, written whenever a detail screen resolves one.
    ///
    /// Only for series already in progress or in the library: caching every series a viewer
    /// merely looked at would grow without bound, and none of those can seed a Next Up row.
    func cacheEpisodes(_ episodes: [SeriesEpisodeRef], forContentId contentId: String) {
        guard !episodes.isEmpty else { return }
        let key = "series|\(contentId)"
        guard previewCache[key] != nil || progress.values.contains(where: { $0.contentId == contentId })
        else { return }
        guard seriesEpisodes[contentId] != episodes else { return }
        seriesEpisodes[contentId] = episodes
        episodeFile.save(seriesEpisodes)
    }

    /// Episode stills keyed by video id, so the rail can show the actual episode rather than
    /// the series backdrop when `use_episode_thumbnails_in_cw` is on.
    func cacheEpisodeThumbnail(_ url: String?, forVideoId videoId: String) {
        guard let url = url?.nilIfBlank, episodeThumbnails[videoId] != url else { return }
        episodeThumbnails[videoId] = url
        persistThumbnails()
    }

    // MARK: Library

    func isInLibrary(_ preview: MetaPreview) -> Bool {
        library.contains { $0.id == preview.rowKey }
    }

    /// - Parameter threshold: the watched threshold, which decides the status a quick add files
    ///   the title under (upstream's `initialStatus`, ede40f195).
    func toggleLibrary(_ preview: MetaPreview, threshold: Double = WatchedThreshold.standard) {
        if let index = library.firstIndex(where: { $0.id == preview.rowKey }) {
            library.remove(at: index)
            recordDeletion(preview.rowKey)
        } else {
            let status = LibraryStatusRules.initialStatus(
                rawType: preview.rawType, activity: statusActivity(for: preview, threshold: threshold)
            )
            library.insert(SavedLibraryItem(
                preview: preview, addedAt: Date(), status: status, statusUpdatedAt: Self.nowMillis
            ), at: 0)
            cancelDeletion(preview.rowKey)
            cache(preview)
        }
        persistLibrary()
    }

    // MARK: Library statuses

    func libraryItem(for preview: MetaPreview) -> SavedLibraryItem? {
        library.first { $0.id == preview.rowKey }
    }

    /// Upstream's `applyLocalStatus`: nil takes the title out of the library, a status puts it in
    /// under that status or moves it there. The stamp is never older than the one it replaces, so
    /// a choice made now always wins the comparison against the status it changed.
    func setStatus(_ status: LibraryStatus?, for preview: MetaPreview) {
        guard let status else {
            if isInLibrary(preview) { removeFromLibrary(preview) }
            return
        }
        if let index = library.firstIndex(where: { $0.id == preview.rowKey }) {
            guard library[index].status != status else { return }
            library[index].status = status
            library[index].statusUpdatedAt = max(Self.nowMillis, (library[index].statusUpdatedAt ?? 0) + 1)
        } else {
            library.insert(SavedLibraryItem(
                preview: preview, addedAt: Date(), status: status, statusUpdatedAt: Self.nowMillis
            ), at: 0)
            cancelDeletion(preview.rowKey)
            cache(preview)
        }
        persistLibrary()
    }

    /// `LibraryStatusAutomation`: moves saved titles to the status their watch activity implies.
    /// Run after watch activity changes; a pass that finds nothing to move writes nothing.
    @discardableResult
    func applyAutomaticStatuses(threshold: Double) -> [LibraryStatusRules.Change] {
        let changes = library.compactMap { item in
            LibraryStatusRules.change(
                rowKey: item.id,
                rawType: item.preview.rawType,
                current: item.status,
                currentUpdatedAt: item.statusUpdatedAt ?? 0,
                activity: statusActivity(for: item.preview, threshold: threshold)
            )
        }
        guard !changes.isEmpty else { return [] }
        for change in changes {
            guard let index = library.firstIndex(where: { $0.id == change.rowKey }) else { continue }
            library[index].status = change.status
            library[index].statusUpdatedAt = change.statusUpdatedAt
        }
        persistLibrary()
        return changes
    }

    /// A pulled status that is newer than this device's (`withNewerStatusFrom`).
    func adoptStatus(_ status: LibraryStatus, updatedAt: Int64, rowKey: String) {
        guard let index = library.firstIndex(where: { $0.id == rowKey }) else { return }
        library[index].status = status
        library[index].statusUpdatedAt = updatedAt
        persistLibrary()
    }

    /// One title's activity in the terms the status rule reads. Progress and watched marks are one
    /// table here, so a finished row is a watched mark and an unfinished one a playback.
    func statusActivity(for preview: MetaPreview, threshold: Double) -> LibraryStatusRules.Activity {
        var activity = LibraryStatusRules.Activity()
        for row in progress.values where row.contentId == preview.id {
            let at = Int64(row.updatedAt.timeIntervalSince1970 * 1000)
            if row.isFinished(threshold: threshold) {
                activity.lastCompletedAt = max(activity.lastCompletedAt, at)
            } else if row.positionSeconds > 0 {
                activity.lastPlayedAt = max(activity.lastPlayedAt, at)
            }
        }
        if !preview.isWatchedAsOneItem {
            activity.isSeriesFullyWatched = isTitleWatched(preview, threshold: threshold)
        }
        return activity
    }

    private static var nowMillis: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    func removeFromLibrary(_ preview: MetaPreview) {
        library.removeAll { $0.id == preview.rowKey }
        recordDeletion(preview.rowKey)
        persistLibrary()
    }

    func cache(_ preview: MetaPreview) {
        cache([preview])
    }

    /// One write for the lot: a remote refresh seeds a preview per row, and writing the whole
    /// cache once per row made a large history quadratic.
    func cache(_ previews: [MetaPreview]) {
        guard !previews.isEmpty else { return }
        for preview in previews { previewCache["\(preview.apiType)|\(preview.id)"] = preview }
        persistPreviews()
    }

    func cachedPreview(contentType: String, contentId: String) -> MetaPreview? {
        previewCache["\(contentType)|\(contentId)"]
    }

    /// Stores a preview under the key a progress row looks it up by. An addon may label a title
    /// `tv` where the account's row says `series`; keyed on the preview's own type, the row
    /// would still find nothing.
    func cache(_ preview: MetaPreview, contentType: String, contentId: String) {
        previewCache["\(contentType)|\(contentId)"] = preview
        persistPreviews()
    }

    /// Titles Continue Watching would show if it had their artwork.
    ///
    /// The rail skips a row with no cached preview, and only this device ever cached one: a
    /// title watched on a phone arrived through account sync with its resume point and nothing
    /// to draw, so the rail stayed empty while the account was full (#4). Same filter as
    /// `continueWatching`, newest first, one per title.
    func progressMissingPreviews(
        threshold: Double,
        withinDays: Int = 0,
        limit: Int = 20
    ) -> [(contentType: String, contentId: String)] {
        let cutoff = Self.cutoffDate(withinDays: withinDays)
        var seen = Set<String>()
        var missing: [(contentType: String, contentId: String)] = []
        for item in progress.values
            .filter({ $0.isInProgress(threshold: threshold) })
            .filter({ item in cutoff.map { item.updatedAt >= $0 } ?? true })
            .sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let key = "\(item.contentType)|\(item.contentId)"
            guard seen.insert(key).inserted, previewCache[key] == nil else { continue }
            missing.append((item.contentType, item.contentId))
            if missing.count >= limit { break }
        }
        return missing
    }

    // MARK: Sync adoption

    /// Applies a row that arrived from the account. Distinct from `record`/`toggleLibrary` so a
    /// pulled row cannot be mistaken for a local action and pushed straight back.
    func adoptProgress(_ incoming: WatchProgress) {
        adoptProgress([incoming])
    }

    /// The batch form, and the one sync should use. Each persist re-encodes every row, fits the
    /// durable budget and rebuilds the Top Shelf; doing that once per pulled row meant a
    /// two-thousand-row pull did it two thousand times on the main actor.
    func adoptProgress(_ rows: [WatchProgress]) {
        // A row this device removed must not come back before the deletion has been pushed —
        // the same rule the saved library already follows below, and for the same reason.
        let accepted = rows.filter { !pendingProgressDeletions.contains($0.videoId) }
        guard !accepted.isEmpty else { return }
        for row in accepted { progress[row.videoId] = row }
        persistProgress()
    }

    func adoptSavedItem(_ item: SavedLibraryItem) {
        // A row this device deleted must not come back before the deletion has been pushed.
        guard !pendingLibraryDeletions.contains(item.id) else { return }
        if let index = library.firstIndex(where: { $0.id == item.id }) {
            library[index] = item
        } else {
            library.append(item)
        }
        library.sort { $0.addedAt > $1.addedAt }
        previewCache[item.preview.rowKey] = item.preview
        persistLibrary()
        persistPreviews()
    }

    /// `advanced_clear_cw_cache`: drops cached artwork and episode stills. Watch progress and
    /// the saved library are left alone — this clears derived data, not the viewer's history.
    func clearContinueWatchingCache() {
        let keep = Set(library.map(\.preview.rowKey))
        previewCache = previewCache.filter { keep.contains($0.key) }
        episodeThumbnails.removeAll()
        persistPreviews()
        persistThumbnails()
    }

    private func recordDeletion(_ rowKey: String) {
        guard !pendingLibraryDeletions.contains(rowKey) else { return }
        pendingLibraryDeletions.append(rowKey)
        deletionFile.save(pendingLibraryDeletions)
    }

    /// Called once the account has accepted the deletes.
    func clearPendingLibraryDeletions(_ keys: [String]) {
        pendingLibraryDeletions.removeAll { keys.contains($0) }
        deletionFile.save(pendingLibraryDeletions)
    }

    /// A row re-added locally is no longer a pending deletion.
    private func cancelDeletion(_ rowKey: String) {
        guard pendingLibraryDeletions.contains(rowKey) else { return }
        pendingLibraryDeletions.removeAll { $0 == rowKey }
        deletionFile.save(pendingLibraryDeletions)
    }

    private func recordProgressDeletion(_ videoIds: [String]) {
        let fresh = videoIds.filter { !pendingProgressDeletions.contains($0) }
        guard !fresh.isEmpty else { return }
        pendingProgressDeletions.append(contentsOf: fresh)
        progressDeletionFile.save(pendingProgressDeletions)
    }

    /// Called once the account has accepted the deletes.
    func clearPendingProgressDeletions(_ keys: [String]) {
        pendingProgressDeletions.removeAll { keys.contains($0) }
        progressDeletionFile.save(pendingProgressDeletions)
    }

    /// Watching something again — or marking it watched — outranks a removal that has not been
    /// pushed yet. Without this the row would be written locally and then deleted on the account.
    private func cancelProgressDeletion(_ videoId: String) {
        guard pendingProgressDeletions.contains(videoId) else { return }
        pendingProgressDeletions.removeAll { $0 == videoId }
        progressDeletionFile.save(pendingProgressDeletions)
    }

    // MARK: Persistence

    private func persistProgress() {
        pendingProgressWrite?.cancel()
        pendingProgressWrite = nil
        progressFile.save(progress)
        activityRevision &+= 1
        // Only what a viewer would notice losing. `fraction > 0.01` is the same floor the
        // Continue Watching rail applies, so this is exactly the rail plus nothing.
        resumeIdentityFile.save(
            DurableLibraryBudget.fitting(progress.values.filter { $0.fraction > 0.01 && $0.fraction < 1 })
        )
        refreshTopShelf()
    }

    private func persistLibrary() {
        libraryFile.save(library)
        activityRevision &+= 1
        libraryIdentityFile.save(DurableLibraryBudget.fitting(library.map(LibraryEntryRef.init)))
        refreshTopShelf()
    }

    // MARK: Reclaim recovery

    /// Puts back anything the durable copies still know about after Caches was emptied.
    ///
    /// Additive on purpose. The purgeable file is the fuller record while it survives — it has the
    /// artwork — so it wins wherever both have a row, and the durable copy only supplies what is
    /// missing. That also makes this a no-op on every launch where nothing was reclaimed, which is
    /// almost all of them.
    ///
    /// A removal cannot be undone by this: the durable copy is rewritten on the same write that
    /// performs the removal, so a title taken out of the library is gone from both.
    private func restoreFromDurableCopies() {
        let refs = libraryIdentityFile.load() ?? []
        // First launch after the upgrade: the durable copies do not exist yet, and nothing would
        // write them until the viewer next added or removed something. That left the library
        // unprotected for exactly as long as nobody touched it — which, for someone who saved
        // forty titles last year and has been watching them since, is indefinitely.
        //
        // Seeding here rather than lazily also means the protection starts at the first launch of
        // the version that promises it, instead of at some later moment the viewer cannot see.
        if refs.isEmpty, !library.isEmpty {
            libraryIdentityFile.save(
                DurableLibraryBudget.fitting(library.map(LibraryEntryRef.init))
            )
        }
        if resumeIdentityFile.load() == nil, !progress.isEmpty {
            resumeIdentityFile.save(
                DurableLibraryBudget.fitting(
                    progress.values.filter { $0.fraction > 0.01 && $0.fraction < 1 }
                )
            )
        }

        if !refs.isEmpty {
            let present = Set(library.map(\.preview.rowKey))
            let restored = refs
                .filter { !present.contains($0.rowKey) }
                .map { $0.restored(preview: previewCache[$0.rowKey]) }
            if !restored.isEmpty {
                library.append(contentsOf: restored)
                library.sort { $0.addedAt > $1.addedAt }
                libraryFile.save(library)
            }
        }

        let resumePoints = resumeIdentityFile.load() ?? []
        var recovered = false
        for row in resumePoints where progress[row.videoId] == nil {
            // Never over a queued deletion: the queue is the record of an intent the account has
            // not been told about yet, and restoring past it is the resurrection bug inverted.
            guard !pendingProgressDeletions.contains(row.videoId) else { continue }
            progress[row.videoId] = row
            recovered = true
        }
        if recovered { progressFile.save(progress) }
    }

    /// Reads the library deletion queue out of its old purgeable home, once.
    ///
    /// Merged rather than replaced, and the old file is left where it is: this build may not be
    /// the one the viewer keeps, and a downgrade that found the queue gone would re-adopt every
    /// row it was holding.
    private func migrateDeletionQueue() {
        guard let stranded = legacyDeletionFile.load(), !stranded.isEmpty else { return }
        let fresh = stranded.filter { !pendingLibraryDeletions.contains($0) }
        guard !fresh.isEmpty else { return }
        pendingLibraryDeletions.append(contentsOf: fresh)
        deletionFile.save(pendingLibraryDeletions)
    }

    private func persistThumbnails() {
        if episodeThumbnails.count > 600 {
            let keep = Set(progress.keys)
            episodeThumbnails = episodeThumbnails.filter { keep.contains($0.key) }
        }
        thumbnailFile.save(episodeThumbnails)
    }

    private func persistPreviews() {
        // Bound the cache so it cannot grow without limit across long-running installs.
        if previewCache.count > 400 {
            let keep = Set(library.map { "\($0.preview.apiType)|\($0.preview.id)" })
                .union(progress.values.map { "\($0.contentType)|\($0.contentId)" })
            previewCache = previewCache.filter { keep.contains($0.key) }
        }
        previewFile.save(previewCache)
        refreshTopShelf()
    }

    /// The Simkl rewatch runs Next Up follows, kept current by the profile root; empty while
    /// rewatches are off. See `projectedNextUp`.
    var rewatchRuns: [RewatchRunPosition] = []

    /// The watched threshold, kept current by the profile root: the shelf lists what Continue
    /// Watching lists.
    @ObservationIgnored var topShelfThreshold = 0.95 {
        didSet { if topShelfThreshold != oldValue { refreshTopShelf() } }
    }

    private func refreshTopShelf() {
        TopShelfSnapshotPublisher.publish(progress: progress, previews: previewCache, threshold: topShelfThreshold)
    }
}

/// Upstream's premiere matching (`applyLibraryPremieres`, 1.2.0-beta.6 32ddc0a45): whether a
/// series' premiere is already on the rail under another card.
enum PremiereMatching {
    static func isShown(_ premiere: ContinueWatchingEntry, among shown: [ContinueWatchingEntry]) -> Bool {
        let id = premiere.progress.contentId
        let shownIds = Set(shown.flatMap(matchIds))
        if shownIds.contains(id) { return true }
        let name = normalizedName(premiere.preview.name)
        guard !name.isEmpty else { return false }
        let namespace = idNamespace(id)
        return shown.contains { item in
            guard normalizedName(item.preview.name) == name else { return false }
            // A title shared by two shows is only the same show when nothing says otherwise: no
            // id of the same namespace that differs.
            guard let namespace else { return true }
            return !matchIds(item).contains { $0 != id && idNamespace($0) == namespace }
        }
    }

    private static func matchIds(_ entry: ContinueWatchingEntry) -> [String] {
        [entry.progress.contentId, CalendarPremieres.videoSeriesId(entry.progress.videoId)].compactMap { $0 }
    }

    static func idNamespace(_ id: String) -> String? {
        if id.hasPrefix("tt") { return "imdb" }
        guard let colon = id.firstIndex(of: ":") else { return nil }
        return id[..<colon].lowercased()
    }

    /// `normalizePremiereName`: NFC, lower case, letters and digits as words.
    static func normalizedName(_ name: String?) -> String {
        let lowered = (name ?? "").precomposedStringWithCanonicalMapping.lowercased()
        return lowered
            .components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
