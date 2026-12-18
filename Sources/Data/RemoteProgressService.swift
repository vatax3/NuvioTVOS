import Foundation
import Observation

/// Fills Continue Watching from a tracking account rather than from this device.
///
/// `watch_progress_source` had been stored, synced and shown in Settings since the port began,
/// and read by nothing: choosing Trakt changed no pixel. This is the reader.
///
/// Two things make it more than a fetch. Trakt reports progress as a **percentage**, with no
/// duration, so the entries it produces carry a synthetic 100-second duration — `fraction` is
/// what every caller actually reads, and it comes out right. And Trakt knows only IMDb ids, so a
/// title watched on the phone and never on this Apple TV has no artwork here; the missing
/// previews are resolved through the installed metadata addons before the rail is built,
/// otherwise those rows would be silently dropped for want of a poster.
@Observable
@MainActor
final class RemoteProgressService {
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    /// Rows already looked up on TMDB, successfully or not. A title with genuinely no still on
    /// TMDB must not be retried on every appearance of Home.
    /// Attempts per episode this session. Counted before the request, so two overlapping passes
    /// do not both ask; capped rather than one-shot, because a single timeout used to cost the
    /// row its still until the profile was rebuilt. Upstream's bounded hydration retry.
    private var enrichmentAttempts: [String: Int] = [:]
    /// Artwork lookups per title this session, bounded the same way: a title no installed addon
    /// knows must not cost a round trip on every appearance of Home.
    private var previewAttempts: [String: Int] = [:]
    private static let enrichmentAttemptLimit = 3

    private let client: StremioClient

    init(client: StremioClient = .shared) {
        self.client = client
    }

    /// Trakt's own resume points expire on their side; refreshing more often than this mostly
    /// spends the account's rate limit.
    private static let minimumInterval: TimeInterval = 120

    func refreshIfNeeded(
        settings: AppSettings,
        library: LibraryStore,
        addons: AddonStore,
        force: Bool = false
    ) async {
        let source = settings.effectiveWatchProgressSource
        guard source != .local else { return }
        if !force, let last = lastRefresh, Date().timeIntervalSince(last) < Self.minimumInterval {
            return
        }
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        if source == .trakt {
            let clientId = settings.tracking.traktClientId
            let token = settings.tracking.traktAccessToken
            guard !clientId.isEmpty, !token.isEmpty else { return }
            let items = await TraktClient.shared.playbackProgress(clientId: clientId, token: token)
            var adopted: [WatchProgress] = []
            for item in items {
                guard var entry = Self.progress(from: item) else { continue }
                if let season = entry.season, let episode = entry.episode, item.type == .series,
                   let mapped = await EpisodeNumbering.shared.addonEpisode(
                       forTraktSeason: season, episode: episode, imdbId: item.imdbId,
                       source: .init(contentId: entry.contentId, library: library, addons: addons),
                       clientId: clientId, token: token
                   ) {
                    entry = Self.relabel(entry, as: mapped)
                }
                if shouldAdopt(entry, into: library) { adopted.append(entry) }
                if library.cachedPreview(contentType: entry.contentType, contentId: entry.contentId) == nil,
                   let preview = await preview(type: item.type.rawValue, id: item.imdbId, addons: addons) {
                    library.cache(preview)
                }
            }
            library.adoptProgress(adopted)
        } else if source == .mdblist {
            guard let token = await MDBListSession.token(settings.tracking) else { return }
            var adopted: [WatchProgress] = []
            defer { library.adoptProgress(adopted) }
            for item in await MDBListClient.shared.playback(token: token) {
                guard var entry = Self.progress(from: item, threshold: settings.watchedThreshold) else { continue }
                if item.contentType == .series, let season = entry.season, let episode = entry.episode,
                   let mapped = await EpisodeNumbering.shared.addonEpisode(
                       forMDBListSeason: season, episode: episode,
                       source: .init(contentId: entry.contentId, library: library, addons: addons),
                       imdbId: Self.imdbId(fromContentId: entry.contentId),
                       tmdbApiKey: settings.tmdb.apiKey
                   ) {
                    entry = Self.relabel(entry, as: mapped)
                }
                if shouldAdopt(entry, into: library) { adopted.append(entry) }
                // MDBList's playback rows carry no artwork, so unlike the Simkl branch there is
                // nothing to seed a preview from. The rail falls back to whatever the addon
                // cached when the title was last opened.
            }
        } else {
            let clientId = settings.tracking.simklClientId
            let token = settings.tracking.simklAccessToken
            guard !clientId.isEmpty, !token.isEmpty else { return }
            let items = (try? await SimklClient.shared.playbackProgress(
                clientId: clientId, token: token
            )) ?? []
            var adopted: [WatchProgress] = []
            var previews: [MetaPreview] = []
            defer {
                library.adoptProgress(adopted)
                library.cache(previews)
            }
            for item in items {
                guard let entry = Self.progress(from: item, threshold: settings.watchedThreshold) else { continue }
                if shouldAdopt(entry, into: library) { adopted.append(entry) }
                if library.cachedPreview(contentType: entry.contentType, contentId: entry.contentId) == nil {
                    previews.append(MetaPreview(
                        id: item.contentId,
                        type: item.type,
                        rawType: item.type.apiString(),
                        name: item.title,
                        poster: item.poster,
                        imdbId: Self.imdbId(fromContentId: item.contentId)
                    ))
                }
            }
        }
        lastRefresh = Date()
    }

    /// Removes a title's resume points from whichever service is supplying them.
    ///
    /// A no-op on the local setting, which is the default — there is nothing remote to remove and
    /// nothing that would bring the row back.
    ///
    /// Failures are swallowed on purpose. The local removal has already happened and is what the
    /// viewer asked for; an error here means the row may return on a later sync, which is worse
    /// than silence but much better than an alert about a tracking account over a gesture that
    /// was about tidying up a rail.
    func removeRemoteProgress(
        contentId: String,
        season: Int? = nil,
        episode: Int? = nil,
        settings: AppSettings
    ) async {
        switch settings.effectiveWatchProgressSource {
        case .trakt:
            let clientId = settings.tracking.traktClientId
            let token = settings.tracking.traktAccessToken
            guard !clientId.isEmpty, !token.isEmpty else { return }
            let items = await TraktClient.shared.playbackProgress(clientId: clientId, token: token)
            let sessions = items.compactMap { item -> RemoteResumePointRemoval.Session? in
                guard let sessionId = item.sessionId else { return nil }
                return .init(
                    sessionId: sessionId, contentId: item.imdbId,
                    season: item.season, episode: item.episode
                )
            }
            for id in RemoteResumePointRemoval.sessions(
                in: sessions, contentId: contentId, season: season, episode: episode
            ) {
                try? await TraktClient.shared.deletePlayback(
                    sessionId: id, clientId: clientId, token: token
                )
            }
        case .simkl:
            let clientId = settings.tracking.simklClientId
            let token = settings.tracking.simklAccessToken
            guard !clientId.isEmpty, !token.isEmpty else { return }
            let items = (try? await SimklClient.shared.playbackProgress(
                clientId: clientId, token: token
            )) ?? []
            let sessions = items.compactMap { item -> RemoteResumePointRemoval.Session? in
                guard let sessionId = item.sessionId else { return nil }
                return .init(
                    sessionId: sessionId, contentId: item.contentId,
                    season: item.season, episode: item.episode
                )
            }
            for id in RemoteResumePointRemoval.sessions(
                in: sessions, contentId: contentId, season: season, episode: episode
            ) {
                try? await SimklClient.shared.deletePlayback(
                    sessionId: id, clientId: clientId, token: token
                )
            }
        case .mdblist:
            guard let token = await MDBListSession.token(settings.tracking) else { return }
            let sessions = await MDBListClient.shared.playback(token: token)
                .compactMap { item -> RemoteResumePointRemoval.Session? in
                    guard let playbackId = item.playbackId else { return nil }
                    return .init(
                        sessionId: playbackId, contentId: item.contentId,
                        season: item.season, episode: item.episode
                    )
                }
            for id in RemoteResumePointRemoval.sessions(
                in: sessions, contentId: contentId, season: season, episode: episode
            ) {
                await MDBListClient.shared.deletePlayback(id: id, token: token)
            }
            // The resume point and the scrobble session are separate records: deleting one and
            // leaving the other means the next sync writes the row back. Same defect Simkl's
            // `delete-playback` fixed in 1.0.26.
            await MDBListClient.shared.clearScrobble(
                contentId: contentId,
                contentType: ContentType.from(
                    season != nil ? ContentType.series.apiString() : ContentType.movie.apiString()
                ),
                imdbId: contentId.hasPrefix("tt") ? contentId : nil,
                season: season,
                episode: episode,
                token: token
            )
        default:
            return
        }
        // The cached refresh timestamp would otherwise hold the removal invisible until the
        // minimum interval elapsed.
        lastRefresh = nil
    }

    private func shouldAdopt(_ entry: WatchProgress, into library: LibraryStore) -> Bool {
        // A position recorded on this device is the better one: it has a real duration and is
        // the exact point the engine can seek to. Remote percentages only fill gaps/newer rows.
        if let local = library.progress(forVideoId: entry.videoId), local.updatedAt >= entry.updatedAt {
            return false
        }
        return true
    }

    /// A resume point moved onto the addon's episode, keyed by the addon's own video id so the
    /// episode list, the watched badge and Next Up all find it. See `EpisodeNumbering`.
    nonisolated static func relabel(_ entry: WatchProgress, as mapped: EpisodeRemap.Entry) -> WatchProgress {
        var moved = entry
        moved.season = mapped.season
        moved.episode = mapped.episode
        moved.videoId = mapped.videoId?.nilIfBlank ?? "\(entry.contentId):\(mapped.season):\(mapped.episode)"
        return moved
    }

    /// Maps one Trakt resume point onto our record.
    ///
    /// Split out and `nonisolated` so the percentage arithmetic and the episode id format can be
    /// tested without a network or a store.
    nonisolated static func progress(from item: TraktClient.PlaybackItem) -> WatchProgress? {
        guard item.progress > 0 else { return nil }
        let videoId: String
        if item.type == .series, let season = item.season, let episode = item.episode {
            videoId = "\(item.imdbId):\(season):\(episode)"
        } else {
            videoId = item.imdbId
        }
        return WatchProgress(
            contentId: item.imdbId,
            contentType: item.type.rawValue,
            videoId: videoId,
            season: item.season,
            episode: item.episode,
            // Trakt gives a percentage and no duration. A nominal duration makes `fraction` exact,
            // and `percentOnly` stops the player reading the percentage as seconds: until 1.0.78 a
            // title left at 45% on another device resumed 45 seconds in (upstream 76a74baef).
            positionSeconds: min(100, max(0, item.progress)),
            durationSeconds: WatchProgress.percentScale,
            updatedAt: item.pausedAt ?? Date(),
            percentOnly: true
        )
    }

    /// MDBList reports a percentage like Trakt does, so the same nominal duration applies, and the
    /// row is percent-only (upstream fe46fd85c). Its runtime is never the episode's: MDBList gives
    /// a show's whole runtime (6ab83f943), which is one more reason the nominal duration stays.
    ///
    /// - Parameter threshold: as for Simkl below — a paused MDBList row is held just under it,
    ///   since with `min_progress` the account keeps a stop short of the bar as a pause at any
    ///   percentage (da8dc1bc6), and only history completes it.
    nonisolated static func progress(from item: MDBListClient.PlaybackEntry, threshold: Double? = nil) -> WatchProgress? {
        guard item.progressPercent > 0 else { return nil }
        let videoId: String
        if item.contentType == .series, let episode = item.episode {
            videoId = "\(item.contentId):\(item.season ?? 0):\(episode)"
        } else {
            videoId = item.contentId
        }
        return WatchProgress(
            contentId: item.contentId,
            contentType: item.contentType.rawValue,
            videoId: videoId,
            season: item.season,
            episode: item.episode,
            positionSeconds: min(
                min(100, max(0, item.progressPercent)),
                threshold.map { WatchProgress.percentScale * ($0 - 0.001) } ?? .infinity
            ),
            durationSeconds: WatchProgress.percentScale,
            updatedAt: item.updatedAt ?? Date(),
            percentOnly: true
        )
    }

    /// - Parameter threshold: the watched threshold the row is read with. A Simkl playback row is a
    ///   position the account keeps open, not a watch it recorded — a recorded watch arrives as
    ///   history — so it is held just under the threshold and stays resumable. Upstream's
    ///   `isProviderPlaybackPosition` (c52e203d2): a stop under Simkl's bar is reported as a pause,
    ///   and the row it leaves at 90% of an 85% bar dropped out of Continue Watching as watched.
    nonisolated static func progress(from item: SimklClient.PlaybackItem, threshold: Double? = nil) -> WatchProgress? {
        guard item.progress > 0 else { return nil }
        let videoId: String
        if item.type == .series, let episode = item.episode {
            videoId = "\(item.contentId):\(item.season ?? 0):\(episode)"
        } else {
            videoId = item.contentId
        }
        // A film keeps the runtime Simkl lists, for the time left on the card; it is still not the
        // length of the file being played, so the row resumes on the stream's own (fe46fd85c).
        let duration = item.durationSeconds > 0 ? item.durationSeconds : WatchProgress.percentScale
        return WatchProgress(
            contentId: item.contentId,
            contentType: item.type.rawValue,
            videoId: videoId,
            season: item.season,
            episode: item.episode,
            positionSeconds: min(duration * item.progress / 100, threshold.map { duration * ($0 - 0.001) } ?? .infinity),
            durationSeconds: duration,
            updatedAt: item.pausedAt ?? Date(),
            percentOnly: true
        )
    }

    // MARK: TMDB enrichment

    /// Episode stills for Continue Watching rows that have none — the reader for
    /// `tmdb_enrich_continue_watching`.
    ///
    /// The rail falls back to the series backdrop when an episode has no still, so every row of a
    /// show looks identical and you cannot tell at a glance which episode you stopped on. That is
    /// what this fixes, and it is why it only ever fills blanks.
    func enrichContinueWatching(
        _ entries: [ContinueWatchingEntry],
        settings: AppSettings,
        library: LibraryStore
    ) async {
        guard settings.tmdb.enrichContinueWatching, settings.tmdb.isUsable else { return }
        let missing = entries.filter {
            $0.episodeThumbnail?.nilIfBlank == nil && $0.progress.season != nil && $0.progress.episode != nil
        }
        guard !missing.isEmpty else { return }

        for entry in missing.prefix(Self.enrichmentBudget) {
            let key = entry.progress.videoId
            let attempts = enrichmentAttempts[key, default: 0]
            guard attempts < Self.enrichmentAttemptLimit else { continue }
            enrichmentAttempts[key] = attempts + 1

            guard let imdbId = entry.preview.imdbId ?? Self.imdbId(fromContentId: entry.progress.contentId),
                  let season = entry.progress.season,
                  let episode = entry.progress.episode
            else { continue }

            let tmdbId = await TMDBClient.shared.tmdbId(
                imdbId: imdbId, type: .series, apiKey: settings.tmdb.apiKey
            )
            guard let tmdbId else { continue }
            let details = await TMDBClient.shared.seasonEpisodes(
                tmdbId: tmdbId,
                season: season,
                apiKey: settings.tmdb.apiKey,
                language: settings.tmdb.language
            )
            guard let still = details.first(where: { $0.episode == episode })?.still else { continue }
            library.cacheEpisodeThumbnail(still, forVideoId: key)
            enrichmentAttempts[key] = Self.enrichmentAttemptLimit
        }
    }

    /// A rail is a handful of rows; without a cap a viewer with a long history would fire off one
    /// TMDB round trip per row on every appearance of Home.
    private static let enrichmentBudget = 12

    nonisolated static func imdbId(fromContentId contentId: String) -> String? {
        contentId.hasPrefix("tt") ? String(contentId.split(separator: ":")[0]) : nil
    }

    // MARK: Missing artwork

    /// Fetches artwork for Continue Watching rows that have none, whatever supplied them.
    ///
    /// The rail cannot draw a row without a preview, and only this device ever cached one — on
    /// playback or on opening a detail screen. Rows from account sync, or from MDBList, arrived
    /// with a resume point and nothing to show, and were skipped (#4). Android hydrates every
    /// entry's metadata the same way.
    func hydrateMissingPreviews(settings: AppSettings, library: LibraryStore, addons: AddonStore) async {
        let missing = library.progressMissingPreviews(
            threshold: settings.watchedThreshold,
            withinDays: settings.tracking.continueWatchingDaysCap
        )
        for row in missing {
            let key = "\(row.contentType)|\(row.contentId)"
            let attempts = previewAttempts[key, default: 0]
            guard attempts < Self.enrichmentAttemptLimit else { continue }
            previewAttempts[key] = attempts + 1
            for type in Self.metaTypes(for: row.contentType) {
                if let preview = await preview(type: type, id: row.contentId, addons: addons) {
                    library.cache(preview, contentType: row.contentType, contentId: row.contentId)
                    previewAttempts[key] = Self.enrichmentAttemptLimit
                    break
                }
            }
        }
    }

    /// The type to ask addons for. Other clients have written `tv` or `show` for a series; no
    /// addon serves those.
    nonisolated static func metaTypes(for contentType: String) -> [String] {
        switch contentType.lowercased() {
        case "movie": return ["movie"]
        case "series": return ["series"]
        case "tv", "show", "shows", "episode": return ["series"]
        default: return [contentType, "series", "movie"]
        }
    }

    private func preview(type: String, id: String, addons: AddonStore) async -> MetaPreview? {
        for addon in addons.addonsProviding(resource: "meta", type: type, id: id) {
            if let meta = try? await client.fetchMeta(addon: addon, type: type, id: id) {
                return meta.preview()
            }
        }
        return nil
    }
}
