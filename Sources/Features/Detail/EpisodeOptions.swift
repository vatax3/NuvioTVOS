import SwiftUI

/// What a long press on an episode card opens.
struct EpisodeOptionsRequest: Identifiable, Hashable {
    var video: Video
    var meta: Meta
    var id: String { video.id }

    static func == (lhs: EpisodeOptionsRequest, rhs: EpisodeOptionsRequest) -> Bool {
        lhs.video.id == rhs.video.id
    }

    func hash(into hasher: inout Hasher) { hasher.combine(video.id) }
}

/// The overlay itself.
///
/// Built on the poster dialog's shape rather than a new one: the two answer the same gesture and
/// a viewer who has learned one should not have to learn the other.
struct EpisodeOptionsDialog: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    @Environment(AddonStore.self) private var addons
    @Environment(SimklAccountStore.self) private var simklAccount
    @Environment(ViewerRatingsStore.self) private var viewerRatings
    @State private var tracking = TrackingWriteService()
    /// The answer to a rewatch action, shown in place: the dialog stays until the viewer leaves it.
    @State private var rewatchStatus: String?

    let request: EpisodeOptionsRequest
    let onPlay: (Video) -> Void
    var onRate: ((Video) -> Void)? = nil
    let onDismiss: () -> Void

    @FocusState private var focused: EpisodeOptionsPolicy.Action?

    private var video: Video { request.video }
    private var meta: Meta { request.meta }

    /// The season's episodes, from the cache the detail screen fills on arrival.
    private var episodes: [SeriesEpisodeRef] { library.seriesEpisodes[meta.id] ?? [] }

    private var reference: SeriesEpisodeRef? {
        episodes.first { $0.videoId == video.id }
    }

    private var context: EpisodeOptionsPolicy.Context {
        let watched = { (id: String) in
            library.isWatched(videoId: id, threshold: settings.watchedThreshold)
        }
        return .init(
            isWatched: watched(video.id),
            hasProgress: (library.progress(forVideoId: video.id)?.fraction ?? 0) > 0,
            isSeasonWatched: EpisodeWatchedSpan.isSeasonWatched(
                video.season ?? 0, in: episodes, isWatched: watched
            ),
            hasPreviousEpisodes: reference.map { target in
                episodes.contains { $0.season > 0 && $0.order < target.order }
            } ?? false,
            canOpenComments: canOpenComments,
            isRewatched: run.map { run in
                SimklRewatchRuns.rewatchedCatalogueEpisodes(of: run.contentId, in: simklAccount.snapshot.rewatchSessions)
                    .contains(.init(season: video.season ?? 0, episode: video.episode ?? 0))
            } ?? false,
            hasActiveRewatch: run != nil,
            canRate: episodeRatingProvider != nil && onRate != nil
        )
    }

    private var episodeRatingMedia: RatingMediaReference {
        RatingMediaReference.from(meta: meta, episode: video)
    }

    private var episodeRatingProvider: TrackingProviderId? {
        guard let provider = settings.effectiveRatingSource,
              ViewerRatings.supports(episodeRatingMedia, provider: provider) else { return nil }
        return provider
    }

    private var currentEpisodeRating: Double? {
        guard let provider = episodeRatingProvider else { return nil }
        return viewerRatings.rating(for: episodeRatingMedia, provider: provider)
    }

    /// The open Simkl rewatch run of this series.
    private var run: RewatchRunPosition? {
        library.rewatchRuns.first { $0.matches(meta.id) || $0.matches(meta.imdbId) }
    }

    private var simklMedia: SimklSyncMedia {
        var ids = meta.preview().trackingIds
        if ids["imdb"] == nil, let imdb = commentsImdbId { ids["imdb"] = imdb }
        return SimklSyncMedia(title: meta.name, year: meta.preview().year, ids: ids)
    }

    /// The same two conditions the title's own Comments button checks.
    private var canOpenComments: Bool {
        settings.tracking.showMetaComments
            && !settings.tracking.traktClientId.isEmpty
            && commentsImdbId != nil
    }

    private var commentsImdbId: String? {
        meta.imdbId?.nilIfBlank ?? (meta.id.hasPrefix("tt") ? meta.id : nil)
    }

    var body: some View {
        ZStack {
            // `episode_options_overlay_style`. The still is drawn under the scrim rather than
            // instead of it: the dialog has to stay readable over whatever the episode looks
            // like, and some stills are nearly white.
            if settings.layout.episodeOptionsOverlayStyle != .none,
               let still = video.thumbnail ?? meta.background {
                RemoteImage(url: still, contentMode: .fill) { Color.clear }
                    .ignoresSafeArea()
                    .blur(radius: settings.layout.episodeOptionsOverlayStyle == .blur ? dp(28) : 0)
                    .opacity(0.55)
            }

            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
                header

                VStack(alignment: .leading, spacing: NuvioTheme.spacing.xs) {
                    ForEach(EpisodeOptionsPolicy.actions(for: context)) { action in
                        row(action)
                    }
                }
                if let rewatchStatus {
                    Text(rewatchStatus)
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(NuvioTheme.spacing.xl)
            .frame(width: dp(380), alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NuvioTheme.radii.xl, style: .continuous)
                    .fill(colors.backgroundElevated)
            )
        }
        .focusSection()
        .onExitCommand(perform: onDismiss)
        .onAppear { focused = EpisodeOptionsPolicy.actions(for: context).first }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
            Text(video.name ?? video.title ?? coordinates)
                .nuvioText(NuvioTypography.headlineLarge)
                .foregroundStyle(colors.textPrimary)
                .lineLimit(2)

            Text(coordinates)
                .nuvioText(NuvioTextStyles.bodyCompact)
                .foregroundStyle(colors.textSecondary)
        }
    }

    private var coordinates: String {
        guard let season = video.season, let episode = video.episode else {
            return meta.name
        }
        return "\(meta.name) · S\(season)E\(episode)"
    }

    private func row(_ action: EpisodeOptionsPolicy.Action) -> some View {
        Button(action: { perform(action) }) {
            HStack(spacing: NuvioTheme.spacing.md) {
                Image(systemName: action.systemImage)
                    .frame(width: dp(22))
                Text(label(action))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .nuvioText(NuvioTextStyles.button)
            .foregroundStyle(action.isDestructive ? colors.error : colors.textPrimary)
            .padding(.horizontal, NuvioTheme.spacing.lg)
            .frame(height: NuvioTheme.components.buttonHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(NuvioRowButtonStyle(cornerRadius: NuvioTheme.radii.lg))
        .focused($focused, equals: action)
        // Named so a UI test can assert the dialog opened at all: a SwiftUI overlay container
        // does not reliably surface as an accessibility element, so a row is its presence.
        .accessibilityIdentifier("episodeOptions.\(action.id)")
    }

    private func label(_ action: EpisodeOptionsPolicy.Action) -> String {
        switch action {
        case .play: return L10n.text("episode_options.play", fallback: "Play")
        case .startFromBeginning:
            return L10n.text("episode_options.start_over", fallback: "Start from the beginning")
        case .markWatched:
            return L10n.text("episode_options.mark_watched", fallback: "Mark watched")
        case .markUnwatched:
            return L10n.text("episode_options.mark_unwatched", fallback: "Mark unwatched")
        case .markSeasonWatched:
            return L10n.text("episode_options.mark_season_watched", fallback: "Mark season watched")
        case .markSeasonUnwatched:
            return L10n.text("episode_options.mark_season_unwatched", fallback: "Mark season unwatched")
        case .markPreviousWatched:
            return L10n.text("episode_options.mark_previous_watched", fallback: "Mark this and everything before it watched")
        case .openComments:
            return L10n.text("episode_options.comments", fallback: "Comments")
        case .markRewatched:
            return L10n.text("episode_options.mark_rewatched", fallback: "Mark as rewatched")
        case .unmarkRewatched:
            return L10n.text("episode_options.mark_not_rewatched", fallback: "Mark as not rewatched")
        case .rateEpisode:
            if let rating = currentEpisodeRating {
                return L10n.format("rating.rated", fallback: "Rated %@/10", ViewerRatings.format(rating))
            }
            return L10n.text("rating.rate_episode", fallback: "Rate episode")
        }
    }

    private func perform(_ action: EpisodeOptionsPolicy.Action) {
        switch action {
        case .play:
            onPlay(video)

        case .startFromBeginning:
            library.clearProgress(videoId: video.id)
            onPlay(video)

        case .markWatched:
            mark([reference].compactMap { $0 }, watched: true)

        case .markUnwatched:
            mark([reference].compactMap { $0 }, watched: false)

        case .markSeasonWatched:
            mark(EpisodeWatchedSpan.season(video.season ?? 0, in: episodes), watched: true)

        case .markSeasonUnwatched:
            // Unwatching takes the whole season as listed, unaired included, so nothing is left
            // marked behind — the same rule `SeriesWatchedWalk` follows for a series.
            mark(episodes.filter { $0.season == video.season }, watched: false)

        case .markPreviousWatched:
            guard let reference else { break }
            mark(EpisodeWatchedSpan.precedingAndIncluding(reference, in: episodes), watched: true)

        case .openComments:
            guard let imdbId = commentsImdbId else { break }
            router.push(.comments(CommentsRequest(
                imdbId: imdbId, contentType: meta.apiType, title: meta.name
            )))

        case .markRewatched:
            Task { await markRewatched() }
            return

        case .unmarkRewatched:
            Task { await removeRewatch() }
            return

        case .rateEpisode:
            onDismiss()
            onRate?(video)
            return
        }
        onDismiss()
    }

    /// "Mark as rewatched": a rewatch asked for directly, pinned to the running session.
    private func markRewatched() async {
        guard let imdb = commentsImdbId else { return }
        rewatchStatus = nil
        await tracking.watched(
            imdbId: imdb, trackingIds: meta.preview().trackingIds, title: meta.name, year: meta.preview().year,
            type: .series, season: video.season, episode: video.episode, videoId: video.id,
            simklAccount: simklAccount, explicitRewatch: true, settings: settings
        )
        // Upstream's messages: recorded, too soon (Simkl's 48 hours), or not recorded.
        if let answer = tracking.lastRewatchAnswer, answer.recordedRewatch {
            rewatchStatus = L10n.text("detail.episode_marked_rewatched", fallback: "Episode marked as rewatched")
        } else if SimklRewatchStatus.fromWire(tracking.lastRewatchAnswer?.rewatchStatus) == .tooSoon {
            rewatchStatus = L10n.text("detail.rewatch_too_soon", fallback: "Simkl did not record this rewatch: the episode was watched less than 48 hours ago.")
        } else {
            rewatchStatus = L10n.text("detail.rewatch_not_recorded", fallback: "Simkl did not record this rewatch.")
        }
    }

    /// "Mark as not rewatched": the episode out of the session it was rewatched in, the canonical
    /// watch left in place.
    private func removeRewatch() async {
        let tracking = settings.tracking
        guard let episode = video.episode,
              let session = SimklRewatchRuns.activeSessionId(
                  for: simklMedia, season: video.season, episode: episode, in: simklAccount.snapshot.rewatchSessions
              )
        else { return }
        let writer = SimklRewatchWriter(clientId: tracking.simklClientId, token: tracking.simklAccessToken)
        let item = SimklRewatchWriter.item(media: simklMedia, season: video.season, episode: episode, videoId: video.id)
        let removed = await writer.remove(SimklRewatchWriter.removalBody(item, rewatchId: session, isMovie: false))
        rewatchStatus = removed
            ? L10n.text("detail.episode_marked_not_rewatched", fallback: "Episode marked as not rewatched")
            : L10n.text("detail.rewatch_not_recorded", fallback: "Simkl did not record this rewatch.")
        if removed { await simklAccount.refresh(tracking: tracking, force: true) }
    }

    /// Writes the local records, then tells the tracking service once per episode.
    ///
    /// One call per episode rather than one for the span, unlike the series walk: Trakt and Simkl
    /// both take a whole show with no coordinates, but neither takes "these nine episodes" in a
    /// shape we already build. A season is nine or twenty calls, not four hundred.
    private func mark(_ targets: [SeriesEpisodeRef], watched: Bool) {
        guard !targets.isEmpty else { return }
        let threshold = settings.watchedThreshold
        AddonEventDispatcher.shared.episodesWatched(
            type: meta.apiType, contentId: meta.id,
            videoIds: targets
                .filter { library.isWatched(videoId: $0.videoId, threshold: threshold) != watched }
                .map { AddonEvents.episodeVideoId(contentId: meta.id, videoId: $0.videoId, season: $0.season, episode: $0.episode) },
            watched: watched, addons: addons.enabledAddons
        )

        for target in targets {
            if watched {
                let duration = library.progress(forVideoId: target.videoId)?.durationSeconds ?? 1
                library.markWatched(
                    contentId: meta.id,
                    contentType: meta.apiType,
                    videoId: target.videoId,
                    season: target.season,
                    episode: target.episode,
                    duration: duration
                )
            } else {
                library.clearProgress(videoId: target.videoId)
            }
        }

        guard let imdb = meta.imdbId?.nilIfBlank ?? (meta.id.hasPrefix("tt") ? meta.id : nil) else {
            return
        }
        let sent = targets
        let preview = meta.preview()
        // The list is on screen already; the numbering service need not fetch it again.
        EpisodeNumbering.shared.remember(meta.episodeRefs, forContentId: meta.id)
        let numbering = EpisodeNumbering.Source(contentId: meta.id, library: library, addons: addons)
        Task {
            for target in sent {
                await tracking.watched(
                    imdbId: imdb,
                    trackingIds: preview.trackingIds,
                    title: meta.name,
                    year: preview.year,
                    type: .series,
                    season: target.season,
                    episode: target.episode,
                    videoId: target.videoId,
                    numbering: numbering,
                    removing: !watched,
                    simklAccount: simklAccount,
                    settings: settings
                )
            }
        }
    }
}
