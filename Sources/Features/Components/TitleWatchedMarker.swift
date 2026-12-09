import Foundation

/// Marking a whole title watched or unwatched, locally and on the tracking account.
///
/// Shared by the poster menu and the Details hero (upstream's hero toggle, extended to series in
/// 1.2.0-beta.5, #4835), so both write the same rows and the same tracking calls.
@MainActor
struct TitleWatchedMarker {
    let library: LibraryStore
    let addons: AddonStore
    let settings: AppSettings
    let tracking: TrackingWriteService

    /// Either half, by the title's kind.
    func toggle(_ preview: MetaPreview, watched: Bool) async {
        if preview.isWatchedAsOneItem {
            markMovie(preview, watched: watched)
        } else {
            await markSeries(preview, watched: watched)
        }
    }

    /// Marks or clears every episode of a series.
    ///
    /// The remote half is one call, not one per episode: both Trakt and Simkl take a show with no
    /// season or episode to mean the whole run, and forty round trips to say what one says would
    /// be forty chances to half-fail.
    func markSeries(_ preview: MetaPreview, watched: Bool) async {
        let episodes = await SeriesEpisodeCatalogue.episodes(
            forContentId: preview.id, library: library, addons: addons
        )
        guard SeriesWatchedWalk.canWalk(episodes) else { return }

        let marked = watched ? SeriesWatchedWalk.episodesToMark(in: episodes) : SeriesWatchedWalk.episodesToClear(in: episodes)
        AddonEventDispatcher.shared.episodesWatched(
            type: preview.rawType, contentId: preview.id,
            videoIds: marked
                .filter { library.isWatched(videoId: $0.videoId, threshold: settings.watchedThreshold) != watched }
                .map { AddonEvents.episodeVideoId(contentId: preview.id, videoId: $0.videoId, season: $0.season, episode: $0.episode) },
            watched: watched, addons: addons.enabledAddons
        )

        if watched {
            for episode in SeriesWatchedWalk.episodesToMark(in: episodes) {
                // Nothing here has a measured runtime, and the store only ever compares a
                // fraction of it — see `markMovie`.
                let duration = library.progress(forVideoId: episode.videoId)?.durationSeconds ?? 1
                library.markWatched(
                    contentId: preview.id,
                    contentType: preview.rawType,
                    videoId: episode.videoId,
                    season: episode.season,
                    episode: episode.episode,
                    duration: duration
                )
            }
        } else {
            for episode in SeriesWatchedWalk.episodesToClear(in: episodes) {
                library.clearProgress(videoId: episode.videoId)
            }
        }

        guard let imdb = preview.imdbId?.nilIfBlank else { return }
        await tracking.watched(
            imdbId: imdb,
            trackingIds: preview.trackingIds,
            title: preview.name,
            year: preview.year,
            type: preview.type,
            season: nil,
            episode: nil,
            removing: !watched,
            settings: settings
        )
    }


    func markMovie(_ preview: MetaPreview, watched: Bool) {
        AddonEventDispatcher.shared.titleWatched(
            type: preview.rawType, id: preview.id, watched: watched,
            wasWatched: library.isWatched(videoId: preview.id, threshold: settings.watchedThreshold),
            addons: addons.enabledAddons
        )
        if watched {
            // A film with no resume point has no measured runtime here, so the local record is
            // written against whatever the addon published — the store only compares a fraction.
            let duration = library.progress(forVideoId: preview.id)?.durationSeconds ?? 1
            library.markWatched(
                contentId: preview.id,
                contentType: preview.rawType,
                videoId: preview.id,
                season: nil,
                episode: nil,
                duration: duration
            )
        } else {
            library.clearProgress(videoId: preview.id)
        }

        // Only a film has somewhere to go on a tracking account: the writers file anything else
        // under shows, and an add-on's single video is neither.
        guard preview.type == .movie, let imdb = preview.imdbId?.nilIfBlank else { return }
        Task {
            await tracking.watched(
                imdbId: imdb,
                trackingIds: preview.trackingIds,
                title: preview.name,
                year: preview.year,
                type: preview.type,
                season: nil,
                episode: nil,
                removing: !watched,
                settings: settings
            )
        }
    }
}
