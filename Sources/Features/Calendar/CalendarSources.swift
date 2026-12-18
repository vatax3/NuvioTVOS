import Foundation

/// Where the calendar's followed series come from, read off the environment.
///
/// Upstream builds its targets from a library that also holds the Simkl and MDBList lists, from
/// watch progress, from watched items and from Next Up seeds. Ours keeps progress and watched
/// episodes in one table and the Simkl list in the account snapshot, so those are the sources;
/// MDBList lists are not part of the local library here, so their read-only exclusion has
/// nothing to act on.
@MainActor
enum CalendarSources {
    private static func isEpisodic(_ type: String) -> Bool {
        type.caseInsensitiveCompare("series") == .orderedSame || type.caseInsensitiveCompare("tv") == .orderedSame
    }

    private static func target(_ preview: MetaPreview) -> CalendarTarget {
        CalendarTarget(
            contentId: preview.id, contentType: preview.rawType, name: preview.name,
            poster: preview.poster, background: preview.background, logo: preview.logo
        )
    }

    /// The local library's series and the Simkl account's shows, the latter under the id the
    /// library already knows them by when it does.
    static func librarySeries(library: LibraryStore, simkl: SimklAccountStore) -> [CalendarTargets.LibrarySeries] {
        var entries = library.library
            .map(\.preview)
            .filter { isEpisodic($0.rawType) }
            .map { preview in
                CalendarTargets.LibrarySeries(
                    target: target(preview),
                    listedAt: library.library.first { $0.preview.rowKey == preview.rowKey }?.addedAt ?? .distantPast,
                    releaseInfo: preview.releaseInfo,
                    localStatus: library.libraryItem(for: preview)?.effectiveStatus
                )
            }
        let byImdb = Dictionary(
            library.previewCache.values.compactMap { preview in preview.imdbId.map { ($0, preview) } },
            uniquingKeysWith: { first, _ in first }
        )
        let iso = ISO8601DateFormatter()
        for entry in simkl.snapshot.entries where !entry.isRewatch && entry.mediaType != .movies {
            guard let show = entry.show, let imdb = show.ids["imdb"]?.nilIfBlank else { continue }
            let known = byImdb[imdb]
            let status = entry.status.flatMap { CalendarTargets.SimklStatus(rawValue: $0.lowercased()) }
            let target = known.map(target) ?? CalendarTarget(
                contentId: imdb, contentType: "series", name: show.title ?? imdb,
                poster: nil, background: nil, logo: nil
            )
            if let index = entries.firstIndex(where: { $0.target.contentId == target.contentId }) {
                entries[index].simklStatus = status
            } else {
                entries.append(CalendarTargets.LibrarySeries(
                    target: target,
                    listedAt: entry.lastWatchedAt.flatMap(iso.date(from:)) ?? .distantPast,
                    simklStatus: status,
                    releaseInfo: show.year.map(String.init)
                ))
            }
        }
        return entries
    }

    /// Every episode row, started or finished, as the moment the viewer last touched the series.
    static func activity(library: LibraryStore) -> [CalendarTargets.Activity] {
        library.progress.values
            .filter { isEpisodic($0.contentType) && $0.season != nil }
            .map { row in
                let preview = library.cachedPreview(contentType: row.contentType, contentId: row.contentId)
                return CalendarTargets.Activity(
                    target: preview.map(target) ?? CalendarTarget(
                        contentId: row.contentId, contentType: row.contentType, name: row.contentId,
                        poster: nil, background: nil, logo: nil
                    ),
                    at: row.updatedAt
                )
            }
    }

    static func premiereCandidates(library: LibraryStore, simkl: SimklAccountStore) -> [CalendarTarget] {
        CalendarTargets.premiereCandidates(
            library: librarySeries(library: library, simkl: simkl),
            // A series is started under its own id or under the one its episode ids carry
            // (upstream's `progressSeriesIds`, 32ddc0a45).
            startedIds: Set(library.progress.values.map(\.contentId))
                .union(library.progress.values.compactMap { CalendarPremieres.videoSeriesId($0.videoId) }),
            currentYear: Calendar.current.component(.year, from: Date())
        )
    }

    /// The followed series, then any premiere candidate not already among them.
    static func targets(library: LibraryStore, simkl: SimklAccountStore, calendar: CalendarStore) -> [CalendarTarget] {
        let followed = CalendarTargets.compute(
            activity: activity(library: library),
            library: librarySeries(library: library, simkl: simkl),
            now: Date(),
            upcomingIds: calendar.upcomingIds
        )
        let ids = Set(followed.map(\.contentId))
        return followed + premiereCandidates(library: library, simkl: simkl).filter { !ids.contains($0.contentId) }
    }

    static func scope(account: NuvioAccountStore, profiles: ProfileStore) -> CalendarStore.Scope {
        if account.isSignedIn, let user = account.syncOwnerId {
            let remote = NuvioSyncService.remoteProfileId(for: profiles)
            return .init(key: "\(user)_p\(remote)", remoteProfileId: remote)
        }
        return .init(key: "local_p\(profiles.activeProfileId)", remoteProfileId: nil)
    }

    static func context(
        library: LibraryStore, simkl: SimklAccountStore, calendar: CalendarStore,
        addons: AddonStore, account: NuvioAccountStore, profiles: ProfileStore
    ) -> CalendarStore.Context {
        CalendarStore.Context(
            scope: scope(account: account, profiles: profiles),
            targets: targets(library: library, simkl: simkl, calendar: calendar),
            addons: addons
        )
    }

    /// Upstream's `libraryPremiereCards` (6ecf6c65): a library series never started, offered
    /// S01E01 from seven days before it airs (when unaired episodes are shown) until seven days
    /// after. It sorts by its air date once aired, and last before that, as theirs does.
    static func premiereEntries(
        calendar: CalendarStore, library: LibraryStore, simkl: SimklAccountStore,
        settings: AppSettings, now: Date = Date()
    ) -> [ContinueWatchingEntry] {
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        let dismissed = settings.layout.dismissedNextUpKeys
        return calendar.series(for: premiereCandidates(library: library, simkl: simkl)).compactMap { series in
            guard let premiere = CalendarPremieres.premiereEpisode(series),
                  let releasedAt = CalendarPolicy.millis(premiere.released) else { return nil }
            let aired = releasedAt <= nowMs
            let inWindow = aired
                ? nowMs - releasedAt <= CalendarPremieres.windowMs
                : settings.layout.showUnairedNextUp && releasedAt - nowMs <= CalendarPremieres.leadMs
            guard inWindow, !NextUpDismissal.isDismissed(contentId: series.contentId, keys: dismissed) else { return nil }
            let released = Date(timeIntervalSince1970: Double(releasedAt) / 1000)
            let preview = library.cachedPreview(contentType: series.contentType, contentId: series.contentId)
                ?? MetaPreview(
                    id: series.contentId, type: .series, rawType: series.contentType, name: series.name,
                    poster: series.poster, background: series.background, logo: series.logo
                )
            return ContinueWatchingEntry(
                progress: WatchProgress(
                    contentId: series.contentId, contentType: series.contentType, videoId: premiere.videoId,
                    season: 1, episode: 1, positionSeconds: 0, durationSeconds: 0,
                    updatedAt: aired ? released : .distantPast
                ),
                preview: preview,
                episodeTitle: "S01E01",
                episodeThumbnail: premiere.thumbnail,
                isNextUp: true,
                episodeReleased: released
            )
        }
    }
}
