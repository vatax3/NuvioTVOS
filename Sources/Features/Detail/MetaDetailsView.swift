import SwiftUI

/// Port of `MetaDetailsScreen`: full-bleed hero with the action row, then the episodes,
/// cast and L10n.text("detail.more_like_this", fallback: "More like this") sections.
struct MetaDetailsView: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AddonStore.self) private var addons
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    @Environment(PluginStore.self) private var plugins
    @Environment(EpisodeShuffleStore.self) private var shuffle
    @Environment(ViewerRatingsStore.self) private var viewerRatings
    @Environment(MediaServerStore.self) private var mediaServers

    let request: DetailRequest

    @Environment(\.shellLeadingInset) private var shellLeadingInset

    /// Owned by the screen rather than the environment: its only state is the outcome of the
    /// last write, which belongs to the title being looked at and should not outlive it.
    @State private var trackingWrites = TrackingWriteService()

    @State private var model = MetaDetailsViewModel()
    @State private var logoFailed = false
    /// Upstream's `LOADING_SKELETON_DELAY_MS` (1.2.0-beta.9, 3273553e): the loading state waits
    /// 300 ms and fades in, so a title that answers from cache opens without flashing it.
    @State private var showsLoadingState = false
    /// The long-press overlay on an episode. Held here rather than on the router because it is
    /// only reachable from this screen and dies with it.
    @State private var episodeOptions: EpisodeOptionsRequest?
    @State private var ratingTarget: RatingDialogTarget?
    @State private var ratingBanner: (message: String, isError: Bool)?
    @State private var ratingBannerTask: Task<Void, Never>?
    @State private var showsShuffleOptions = false
    /// Upstream's `onLibraryLongPress`: holding the library button chooses the status.
    @State private var showsStatusPicker = false
    @State private var libraryButtonFocused = false
    @State private var swallowsLibraryPress = false
    /// Whether the season picker has already been moved to where the viewer left off. One shot:
    /// after that the selection belongs to whoever pressed a chip.
    @State private var didSeedSeason = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                backdrop(
                    size: proxy.size,
                    bleed: shellLeadingInset + proxy.safeAreaInsets.leading
                )

                if model.isLoading && model.meta == nil {
                    if showsLoadingState {
                        NuvioLoadingView(message: L10n.text("detail.loading", fallback: "Loading details…"))
                            .transition(.opacity)
                    }
                } else if let meta = model.meta {
                    content(meta: meta, size: proxy.size)
                } else {
                    ErrorStateView(message: model.error ?? L10n.text("detail.unknown_error", fallback: "Unknown error")) {
                        Task { await model.load(request: request, addonStore: addons, settings: settings, mediaServers: mediaServers) }
                    }
                }
            }
        }
        .ignoresSafeArea()
        .background(colors.background)
        // More like this, the franchise row and the cast rail.
        .customPosterScreen(.details, settings: settings)
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            withAnimation(.easeOut(duration: 0.25)) { showsLoadingState = true }
        }
        .task {
            shuffle.beginVisit(contentId: request.id)
            await model.load(request: request, addonStore: addons, settings: settings, mediaServers: mediaServers)
        }
        .task(id: settings.effectiveRatingSource) {
            await viewerRatings.ensureLoaded(settings: settings)
        }
        // The episode list is what lets Continue Watching offer the *next* episode once one is
        // finished, and the rail is drawn before any addon could answer. Cached here rather than
        // fetched there. See `NextUpProjection`.
        .onChange(of: model.meta?.videos.count ?? 0, initial: true) { _, _ in
            guard let meta = model.meta, meta.type == .series else { return }
            library.cacheEpisodes(meta.episodeRefs, forContentId: meta.id)
        }
        // Open on the season the viewer is in the middle of, not on season 1. The episode list
        // then agrees with the *Play* button beside it, which has always named this episode.
        .onChange(of: model.meta?.id, initial: true) { _, _ in seedSeason() }
        .overlay {
            if let request = episodeOptions {
                EpisodeOptionsDialog(
                    request: request,
                    onPlay: { playEpisode($0) },
                    onRate: { video in openEpisodeRating(meta: request.meta, video: video) },
                    onDismiss: { episodeOptions = nil }
                )
            } else if let target = ratingTarget {
                RatingDialog(
                    target: target,
                    onResult: { saved, removed, provider in
                        showRatingResult(saved: saved, removed: removed, provider: provider)
                    },
                    onDismiss: { ratingTarget = nil }
                )
            } else if showsShuffleOptions {
                EpisodeShuffleDialog(
                    contentId: request.id,
                    offering: shuffleOfferingLabel,
                    onDismiss: { showsShuffleOptions = false }
                )
            } else if showsStatusPicker, let meta = model.meta {
                LibraryStatusPicker(
                    preview: meta.preview(),
                    onAdd: { status in
                        library.setStatus(status, for: meta.preview())
                        announceLibraryChange(meta.preview(), added: true)
                    },
                    onRemove: {
                        showsStatusPicker = false
                        toggleLibrary(meta)
                    },
                    onDismiss: { showsStatusPicker = false }
                )
            }
        }
    }

    /// What the shuffle dialog says *Play* is currently offering.
    private var shuffleOfferingLabel: String? {
        guard let meta = model.meta, let target = shuffledTarget(meta),
              let season = target.season, let episode = target.episode
        else { return nil }
        let code = String(format: "S%02dE%02d", season, episode)
        guard let name = (target.name ?? target.title)?.nilIfBlank else { return code }
        return "\(code) · \(name)"
    }

    // MARK: Backdrop

    /// Full-bleed for the same reason Home's is: the shell lays every destination out beside the
    /// menu column, so a backdrop that stops at the column leaves a hard vertical seam and a
    /// tenth of the screen of flat grey. `bleed` gives that back — see `bleedingLeading`.
    private func backdrop(size: CGSize, bleed: CGFloat) -> some View {
        ArtworkBackdropView(
            url: model.meta?.backdropUrl ?? request.heroBackdropUrl,
            mode: settings.layout.detailBackgroundMode,
            fullScreen: true,
            size: size,
            bleed: bleed,
            background: colors.background
        )
    }

    // MARK: Content

    private func content(meta: Meta, size: CGSize) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxl) {
                hero(meta: meta)
                    .frame(
                        width: size.width * NuvioTheme.layout.detailsHeroWidthFraction,
                        alignment: .bottomLeading
                    )
                    .frame(
                        height: size.height * NuvioTheme.layout.detailsHeroHeightFraction,
                        alignment: .bottomLeading
                    )
                    .padding(.horizontal, NuvioTheme.layout.tvSafeHorizontal)

                if meta.type == .series, !model.seasons.isEmpty {
                    EpisodesSection(
                        model: model,
                        meta: meta,
                        resumeEpisodeId: resumeEpisodeId(meta),
                        entryEpisodeId: request.entryEpisodeVideoId,
                        onPlay: playEpisode,
                        onLongPress: { episodeOptions = .init(video: $0, meta: meta) }
                    )
                }

                // YouTube cards hand off to the YouTube app, so without it they are left out
                // (`trailerItems`); an addon's direct trailers play here and always show.
                if !trailerItems(meta).isEmpty {
                    TrailerSection(trailers: trailerItems(meta), meta: meta)
                }

                if !meta.castMembers.isEmpty {
                    CastSection(members: meta.castMembers)
                }

                if !meta.networks.isEmpty {
                    CompanySection(
                        title: L10n.text("detail.networks", fallback: "Networks"),
                        companies: meta.networks,
                        contentType: meta.apiType,
                        isNetwork: true
                    )
                }

                if !meta.productionCompanies.isEmpty {
                    CompanySection(
                        title: L10n.text("detail.studios", fallback: "Studios"),
                        companies: meta.productionCompanies,
                        contentType: meta.apiType,
                        isNetwork: false
                    )
                }

                // Before L10n.text("detail.more_like_this", fallback: "More like this"), because a franchise is a stronger answer to "what do
                // I watch next" than a genre match is.
                if let collection = model.collection {
                    CatalogRowView(
                        title: collection.name,
                        items: collection.items,
                        showsSeeAll: false,
                        backdropExpandEnabled: false,
                        onSelect: { router.openDetail($0) }
                    )
                }

                if !model.moreLikeThis.isEmpty {
                    CatalogRowView(
                        title: L10n.text("detail.more_like_this", fallback: "More like this"),
                        items: model.moreLikeThis,
                        showsSeeAll: false,
                        backdropExpandEnabled: false,
                        onSelect: { router.openDetail($0) }
                    )
                }
            }
            .padding(.bottom, NuvioTheme.spacing.rail.tailPadding)
        }
        .scrollClipDisabled()
    }

    // MARK: Hero

    private func hero(meta: Meta) -> some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
            Spacer(minLength: 0)

            if let logo = meta.logo?.nilIfBlank, !logoFailed {
                RemoteImage(url: logo, contentMode: .fit, onFailure: { logoFailed = true }) {
                    Color.clear
                }
                .frame(height: dp(110), alignment: .leading)
                .frame(minWidth: dp(120), maxWidth: dp(320), alignment: .leading)
            } else {
                Text(meta.name)
                    .nuvioText(NuvioTextStyles.display)
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(2)
            }

            metaRow(meta)

            if settings.layout.detailRatingsVisibility.showsTitleRating,
               let ratings = model.ratings, !ratings.isEmpty {
                RatingsStrip(ratings: ratings)
            }

            if let description = meta.description?.nilIfBlank {
                Text(description)
                    .nuvioText(NuvioTextStyles.bodyCompact)
                    .foregroundStyle(colors.textSecondary)
                    .lineLimit(4)
                    .multilineTextAlignment(.leading)
            }

            if !meta.genres.isEmpty {
                Text(meta.genres.prefix(4).joined(separator: " · "))
                    .nuvioText(NuvioTextStyles.metadata)
                    .foregroundStyle(colors.textTertiary)
            }

            actionRow(meta)
                .padding(.top, NuvioTheme.spacing.sm)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metaRow(_ meta: Meta) -> some View {
        HStack(spacing: NuvioTheme.spacing.md) {
            if settings.layout.detailRatingsVisibility.showsTitleRating, let rating = meta.imdbRating {
                RatingLabel(rating: rating)
            }
            ForEach(metaTokens(meta), id: \.self) { token in
                Text(token)
                    .nuvioText(NuvioTextStyles.metadata)
                    .foregroundStyle(colors.textSecondary)
            }
            if let age = meta.ageRating?.nilIfBlank {
                NuvioBadge(text: age)
            }
        }
    }

    private func metaTokens(_ meta: Meta) -> [String] {
        var tokens: [String] = []
        if let info = meta.preview().releaseLabel(fullDate: settings.layout.showFullReleaseDate) {
            tokens.append(info)
        }
        if let runtime = meta.runtime?.nilIfBlank { tokens.append(runtime) }
        if let status = meta.status?.nilIfBlank, meta.type == .series { tokens.append(status) }
        if meta.type == .series, !meta.seasons.isEmpty {
            let count = meta.seasons.count
            tokens.append(
                count == 1
                    ? L10n.text("detail.season_one", fallback: "1 season")
                    : L10n.format("detail.seasons_many", fallback: "%@ seasons", "\(count)")
            )
        }
        return tokens
    }

    private func actionRow(_ meta: Meta) -> some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
            actionButtons(meta)
            playbackUnavailableBanner(meta)
            trackingWriteBanner
            ratingResultBanner
        }
    }

    /// Whether anything installed could answer a stream request for this title.
    ///
    /// `isLoaded` is keyed on a manifest having arrived rather than on the store having run:
    /// `AddonStore.init` always produces a list — two defaults at worst — but a purged manifest
    /// cache leaves those records with no `resources` to read, and an empty read must not be
    /// mistaken for "nothing serves this".
    private var availability: PlaybackAvailability {
        let manifests = addons.addons
        return PlaybackAvailability(
            addons: manifests,
            scrapers: plugins.enabledScrapers,
            isLoaded: !manifests.isEmpty
        )
    }

    /// The video *Play* would open, so the button can be judged on what it would actually do.
    ///
    /// Three callers read this — the button's label, its availability, and the press itself — and
    /// they must agree, or the button names one episode and plays another.
    private func playTarget(_ meta: Meta) -> Video? {
        guard meta.type == .series else { return nil }
        if let shuffled = shuffledTarget(meta) { return shuffled }
        return nextUp(meta)
    }

    /// Moves the season picker to the season holding the episode the viewer is up to.
    ///
    /// Seeded from `nextUp` rather than `playTarget`: `playTarget` falls through to a random
    /// episode when shuffle is on and nothing is in progress, which would open the screen on a
    /// different season every time. `nextUp` already resolves a resume point first, and that is
    /// what "where I am" means.
    private func seedSeason() {
        guard !didSeedSeason, let meta = model.meta, meta.type == .series, !model.seasons.isEmpty
        else { return }
        didSeedSeason = true
        // The Continue Watching card's own episode first, when the page was opened from one.
        let entry = request.entryEpisodeVideoId.flatMap { id in meta.videos.first { $0.id == id } }
        guard let season = MetaDetailsViewModel.openingSeason(
            resuming: entry ?? nextUp(meta), in: model.seasons
        ) else { return }
        model.selectedSeason = season
    }

    /// The episode in the list to bring into view: the one *Play* would open, when it is in the
    /// season on screen. It takes no focus — claiming it would open the screen scrolled past the
    /// hero, with *Play* itself off screen.
    private func resumeEpisodeId(_ meta: Meta) -> String? {
        guard let target = nextUp(meta), target.season == model.selectedSeason else { return nil }
        return target.id
    }

    private func nextUp(_ meta: Meta) -> Video? {
        model.nextUpEpisode(
            library: library,
            threshold: settings.watchedThreshold,
            fromFurthest: settings.layout.nextUpFromFurthestEpisode,
            includeUnaired: settings.layout.showUnairedNextUp
        )
    }

    private var isShuffling: Bool {
        shuffle.isShuffling(
            contentId: request.id,
            type: model.meta?.type ?? .unknown,
            isAvailable: settings.layout.randomEpisodeEnabled
        )
    }

    /// The shuffled episode, or nil when shuffle is off — **or when something is already in
    /// progress**, which is upstream's rule and the right one: a half-watched episode is a
    /// commitment the viewer made, and a random pick is not the answer to "I was in the middle
    /// of this". Shuffle resumes first and randomises only once there is nothing to resume.
    private func shuffledTarget(_ meta: Meta) -> Video? {
        guard isShuffling else { return nil }
        if let resume = inProgressEpisode(meta) { return resume }
        return shuffle.episode(
            surface: .detail,
            contentId: request.id,
            videos: meta.watchableEpisodes(includeUnaired: settings.layout.showUnairedNextUp),
            watched: watchedEpisodeIds(meta),
            includesWatched: shuffle.settings(forContentId: request.id).includesWatched
        )
    }

    /// The episode with a real, unfinished position on it — the most recently touched one.
    private func inProgressEpisode(_ meta: Meta) -> Video? {
        meta.videos
            .compactMap { video -> (Video, WatchProgress)? in
                guard let progress = library.progress(forVideoId: video.id),
                      progress.isInProgress(threshold: settings.watchedThreshold)
                else { return nil }
                return (video, progress)
            }
            .max { $0.1.updatedAt < $1.1.updatedAt }?
            .0
    }

    private func watchedEpisodeIds(_ meta: Meta) -> Set<String> {
        Set(
            meta.videos
                .filter { library.isWatched(videoId: $0.id, threshold: settings.watchedThreshold) }
                .map(\.id)
        )
    }

    private func canPlay(_ meta: Meta) -> Bool {
        let target = playTarget(meta)
        let videoId = target?.id ?? meta.id
        if mediaServers.canServe(videoId: videoId) { return true }
        return availability.canStream(
            type: meta.apiType,
            videoId: videoId,
            video: target
        )
    }

    private func actionButtons(_ meta: Meta) -> some View {
        HStack(spacing: NuvioTheme.spacing.md) {
            Button(action: { play(meta: meta) }) {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    Image(systemName: "play.fill")
                    Text(playLabel(meta))
                }
                .nuvioText(NuvioTextStyles.button)
                .padding(.horizontal, NuvioTheme.spacing.xl)
                .frame(height: NuvioTheme.components.buttonHeight)
            }
            .buttonStyle(NuvioPillButtonStyle(emphasis: .primary))
            // Safe to disable because the row never consists of this button alone — Add to
            // Library is unconditional, so focus always has somewhere to land. The episode
            // cards below are deliberately *not* disabled for the same reason inverted: they
            // are the whole row, and an unfocusable rail is how 1.0.37 lost every catalog.
            .disabled(!canPlay(meta))

            // Only for a series, and only when the viewer has turned the feature on in Layout
            // settings — otherwise the row grows a control most people have no use for.
            if meta.type == .series, settings.layout.randomEpisodeEnabled {
                Button(action: { showsShuffleOptions = true }) {
                    Image(systemName: "shuffle")
                        .nuvioText(NuvioTextStyles.button)
                        .frame(width: NuvioTheme.components.buttonHeight, height: NuvioTheme.components.buttonHeight)
                }
                .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary, selected: isShuffling))
                .accessibilityLabel(L10n.text("detail.shuffle", fallback: "Shuffle"))
            }

            Button(action: {
                if swallowsLibraryPress {
                    swallowsLibraryPress = false
                    return
                }
                toggleLibrary(meta)
            }) {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    // A bookmark, as upstream's hero shows since 86208c8e6 and the cards' badge.
                    Image(systemName: library.isInLibrary(meta.preview()) ? "bookmark.fill" : "plus")
                    Text(library.isInLibrary(meta.preview()) ? L10n.text("detail.in_library", fallback: "In Library") : L10n.text("detail.add_to_library", fallback: "Add to Library"))
                }
                .nuvioText(NuvioTextStyles.button)
                .padding(.horizontal, NuvioTheme.spacing.xl)
                .frame(height: NuvioTheme.components.buttonHeight)
            }
            .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary, selected: library.isInLibrary(meta.preview())))
            .onFocusChange { libraryButtonFocused = $0 }
            .onSelectHold(isFocused: libraryButtonFocused, swallowsNextPress: $swallowsLibraryPress) {
                showsStatusPicker = true
            }

            if canToggleWatched(meta) {
                let watched = library.isTitleWatched(meta.preview(), threshold: settings.watchedThreshold)
                Button(action: {
                    let marker = TitleWatchedMarker(
                        library: library, addons: addons, settings: settings, tracking: trackingWrites
                    )
                    Task { await marker.toggle(meta.preview(), watched: !watched) }
                }) {
                    Image(systemName: watched ? "eye.fill" : "eye")
                        .nuvioText(NuvioTextStyles.button)
                        .frame(width: NuvioTheme.components.buttonHeight, height: NuvioTheme.components.buttonHeight)
                }
                .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary, selected: watched))
                .accessibilityLabel(watched
                    ? L10n.text("poster_options.mark_unwatched")
                    : L10n.text("poster_options.mark_watched"))
            }

            if let provider = settings.effectiveRatingSource {
                let media = RatingMediaReference.from(meta: meta)
                if ViewerRatings.supports(media, provider: provider) {
                    RatingActionButton(
                        rating: viewerRatings.rating(for: media, provider: provider),
                        onTap: {
                            ratingTarget = RatingDialogTarget(
                                media: media,
                                title: meta.name,
                                subtitle: nil,
                                provider: provider
                            )
                        }
                    )
                }
            }

            if settings.tracking.showMetaComments,
               !settings.tracking.traktClientId.isEmpty,
               let imdbId = meta.imdbId?.nilIfBlank ?? (meta.id.hasPrefix("tt") ? meta.id : nil) {
                Button(action: {
                    router.push(.comments(CommentsRequest(
                        imdbId: imdbId, contentType: meta.apiType, title: meta.name
                    )))
                }) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .nuvioText(NuvioTextStyles.button)
                        .frame(width: NuvioTheme.components.buttonHeight, height: NuvioTheme.components.buttonHeight)
                }
                .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))
                .accessibilityLabel(L10n.text("detail.comments", fallback: "Comments"))
            }

            if settings.layout.detailPageTrailerButtonEnabled, let trailer = trailerYouTubeId(meta) {
                Button(action: { TrailerLauncher.open(youTubeId: trailer) }) {
                    Image(systemName: "film")
                        .nuvioText(NuvioTextStyles.button)
                        .frame(width: NuvioTheme.components.buttonHeight, height: NuvioTheme.components.buttonHeight)
                }
                .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))
                .accessibilityLabel(L10n.text("detail.trailer", fallback: "Trailer"))
                .disabled(!TrailerLauncher.isAvailable)
            }
        }
    }

    /// Stremio and TMDB both hand back YouTube ids; either source is fine.
    /// Every trailer the metadata carries, addon entries first so their names and languages
    /// survive, then any bare TMDB id that was not already covered.
    private func trailerItems(_ meta: Meta) -> [TrailerItem] {
        var seen = Set<String>()
        var items: [TrailerItem] = []
        // Direct trailers first: they play here, where a YouTube one leaves the app (upstream
        // lists them first in its builds without YouTube playback, 3b8e9900e).
        for trailer in meta.trailers {
            guard let url = trailer.url?.nilIfBlank, seen.insert(url).inserted else { continue }
            items.append(TrailerItem(
                youTubeId: "", name: trailer.name?.nilIfBlank, kind: trailer.type?.nilIfBlank,
                language: trailer.lang?.nilIfBlank, directURL: url, thumbnail: trailer.thumbnail,
                description: trailer.description?.nilIfBlank
            ))
        }
        // YouTube ones only when the YouTube app is there to open them.
        guard TrailerLauncher.isAvailable else { return items }
        for trailer in meta.trailers {
            guard let id = (trailer.ytId?.nilIfBlank ?? trailer.source?.nilIfBlank),
                  seen.insert(id).inserted else { continue }
            items.append(TrailerItem(
                youTubeId: id, name: trailer.name?.nilIfBlank, kind: trailer.type?.nilIfBlank,
                language: trailer.lang?.nilIfBlank, description: trailer.description?.nilIfBlank
            ))
        }
        for id in meta.trailerYtIds {
            guard let id = id.nilIfBlank, seen.insert(id).inserted else { continue }
            items.append(TrailerItem(youTubeId: id, name: nil, kind: nil, language: nil))
        }
        return items
    }

    /// The local store is written immediately — the button must answer the press — and the
    /// tracking account is written after, because a network round trip is not something to make
    /// somebody watch. The banner below is what stops a failed remote write from passing for
    /// success, which is the whole reason this path exists.
    private func toggleLibrary(_ meta: Meta) {
        let preview = meta.preview()
        library.toggleLibrary(preview, threshold: settings.watchedThreshold)
        announceLibraryChange(preview, added: library.isInLibrary(preview))
    }

    private func announceLibraryChange(_ preview: MetaPreview, added: Bool) {
        AddonEventDispatcher.shared.libraryMembership(
            type: preview.rawType, id: preview.id, added: added, addons: addons.enabledAddons
        )
        Task { await trackingWrites.library(preview, added: added, settings: settings) }
    }

    /// Upstream's hero watched toggle: a film or any one-item video, and since 1.2.0-beta.5
    /// (#4835) a series with aired main-season episodes, which it marks or clears all at once.
    private func canToggleWatched(_ meta: Meta) -> Bool {
        let preview = meta.preview()
        if preview.isWatchedAsOneItem { return true }
        return meta.type == .series && meta.videos.contains { ($0.season ?? 0) > 0 && $0.episode != nil }
    }

    /// Says why *Play* is greyed out. A disabled button with no explanation reads as a bug in
    /// the app rather than as a missing addon, which is the one thing the viewer can fix.
    @ViewBuilder
    private func playbackUnavailableBanner(_ meta: Meta) -> some View {
        if !canPlay(meta) {
            Label(
                L10n.text(
                    "detail.playback_unavailable",
                    fallback: "No enabled addon or scraper can serve streams for this title."
                ),
                systemImage: "exclamationmark.triangle"
            )
            .nuvioText(NuvioTextStyles.bodyCompact)
            .foregroundStyle(colors.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: dp(620), alignment: .leading)
        }
    }

    /// Only ever shown for a remote failure. A write that went exactly where it was asked to
    /// needs no announcement.
    @ViewBuilder
    private var trackingWriteBanner: some View {
        if case .remoteFailed(let provider, let reason) = trackingWrites.lastResult {
            Label(
                "Saved on this Apple TV only — \(provider.rawValue.capitalized) refused it: \(reason)",
                systemImage: "exclamationmark.icloud"
            )
            .nuvioText(NuvioTextStyles.bodyCompact)
            .foregroundStyle(colors.error)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: dp(620), alignment: .leading)
        }
    }

    @ViewBuilder
    private var ratingResultBanner: some View {
        if let banner = ratingBanner {
            Label(banner.message, systemImage: banner.isError ? "exclamationmark.icloud" : "star.fill")
                .nuvioText(NuvioTextStyles.bodyCompact)
                .foregroundStyle(banner.isError ? colors.error : colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: dp(620), alignment: .leading)
        }
    }

    private func openEpisodeRating(meta: Meta, video: Video) {
        guard let provider = settings.effectiveRatingSource else { return }
        let media = RatingMediaReference.from(meta: meta, episode: video)
        guard ViewerRatings.supports(media, provider: provider) else { return }
        let subtitle: String
        if let season = video.season, let episode = video.episode {
            subtitle = "\(meta.name) · S\(season)E\(episode)"
        } else {
            subtitle = meta.name
        }
        ratingTarget = RatingDialogTarget(
            media: media,
            title: video.name ?? video.title ?? subtitle,
            subtitle: subtitle,
            provider: provider
        )
    }

    private func showRatingResult(saved: Bool, removed: Bool, provider: TrackingProviderId) {
        let message: String
        if !saved {
            message = L10n.format("rating.failed", fallback: "Couldn't update your rating on %@", provider.displayName)
        } else if removed {
            message = L10n.text("rating.removed", fallback: "Rating removed")
        } else {
            message = L10n.text("rating.saved", fallback: "Rating saved")
        }
        ratingBanner = (message, !saved)
        ratingBannerTask?.cancel()
        ratingBannerTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            ratingBanner = nil
        }
    }

    private func trailerYouTubeId(_ meta: Meta) -> String? {
        meta.trailerYtIds.first?.nilIfBlank
            ?? meta.trailers.compactMap { $0.ytId?.nilIfBlank ?? $0.source?.nilIfBlank }.first
    }

    private func playLabel(_ meta: Meta) -> String {
        if meta.type == .series {
            // `playTarget` rather than its own lookup: the label and the press used to resolve
            // the episode separately, which was harmless only while they resolved it the same
            // way. Shuffle makes them disagree.
            guard let next = playTarget(meta), let season = next.season, let episode = next.episode
            else {
                // Shuffle on with nothing left to offer is a state the button has to admit to,
                // because the viewer's next move is to include watched episodes.
                return isShuffling
                    ? L10n.text("detail.shuffle_exhausted", fallback: "No episodes left")
                    : L10n.text("detail.play", fallback: "Play")
            }
            let code = String(format: "S%02dE%02d", season, episode)
            if isShuffling, inProgressEpisode(meta) == nil {
                return L10n.format("detail.shuffle_play", fallback: "Shuffle %@", code)
            }
            return L10n.format("detail.play_episode", fallback: "Play %@", code)
        }
        // A finished film restarts from the top (`PlayerView.resumePosition`), so it is *Play*.
        if let progress = library.progress(forVideoId: meta.id),
           progress.isInProgress(threshold: settings.watchedThreshold) {
            return L10n.text("detail.resume", fallback: "Resume")
        }
        return L10n.text("detail.play", fallback: "Play")
    }

    // MARK: Actions

    private func play(meta: Meta) {
        library.cache(meta.preview())
        if meta.type == .series {
            guard let next = playTarget(meta) else { return }
            playEpisode(next)
        } else {
            router.openStreams(StreamRequest(
                videoId: meta.id,
                contentType: meta.apiType,
                title: meta.name,
                contentId: meta.id,
                contentName: meta.name,
                poster: meta.poster,
                backdrop: meta.backdropUrl,
                logo: meta.logo,
                year: meta.releaseInfo,
                imdbId: meta.imdbId
            ))
        }
    }

    private func playEpisode(_ video: Video) {
        guard let meta = model.meta else { return }
        // The cards stay focusable when nothing can serve them, so the gate lives on the action.
        // Silent is acceptable here and only here: the banner above the episodes already says
        // why, since `idPrefixes` are declared per series and not per episode.
        guard availability.canStream(type: meta.apiType, videoId: video.id, video: video) else { return }
        library.cache(meta.preview())
        router.openStreams(streamRequest(for: video, meta: meta))
    }

    private func streamRequest(for video: Video, meta: Meta) -> StreamRequest {
        StreamRequest(
            videoId: video.id,
            contentType: meta.apiType,
            title: meta.name,
            contentId: meta.id,
            contentName: meta.name,
            poster: meta.poster,
            backdrop: video.thumbnail ?? meta.backdropUrl,
            logo: meta.logo,
            season: video.season,
            episode: video.episode,
            episodeName: video.displayTitle,
            year: meta.releaseInfo,
            imdbId: meta.imdbId,
            nextUpVideoId: model.episodeAfter(video)?.id
        )
    }
}

// MARK: - Episodes (port of EpisodesSection)

/// Upstream 1.2.0-beta.5 (0c757253, #4927): Right on a season's last episode opens the next
/// season on its first, Left on the first opens the previous season on its last, in tab order;
/// nothing past either end.
enum SeasonEdge {
    static func neighbour(of season: Int, in seasons: [Int], forward: Bool) -> Int? {
        guard let index = seasons.firstIndex(of: season) else { return nil }
        let next = index + (forward ? 1 : -1)
        return seasons.indices.contains(next) ? seasons[next] : nil
    }

    /// A held key repeats; only a press this long after the last crossing crosses again.
    static let repeatGuard: TimeInterval = 0.6
}

struct EpisodesSection: View {
    /// The row's card focus, which `railFocusMemory` steers when D-pad travel enters it.
    @FocusState private var focusedKey: String?
    @Environment(\.nuvioColors) private var colors
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(SimklAccountStore.self) private var simklAccount

    let model: MetaDetailsViewModel
    let meta: Meta

    /// The episodes the open Simkl rewatch run of this series has covered (`rewatchedCatalogueEpisodesOf`).
    private var rewatchedEpisodes: Set<SimklRewatchRuns.EpisodeNumber> {
        guard let run = library.rewatchRuns.first(where: { $0.matches(meta.id) || $0.matches(meta.imdbId) }) else { return [] }
        return SimklRewatchRuns.rewatchedCatalogueEpisodes(of: run.contentId, in: simklAccount.snapshot.rewatchSessions)
    }
    /// The episode to bring into view when the list appears, or nil to leave it at the start.
    let resumeEpisodeId: String?
    /// The episode a Continue Watching card opened the page on. Unlike `resumeEpisodeId` it takes
    /// focus, once: the viewer asked for that episode, so the row is where they want to be.
    var entryEpisodeId: String? = nil
    @State private var didFocusEntry = false
    /// When the row last crossed into another season, so a held key crosses only one.
    @State private var lastSeasonCrossing = Date.distantPast
    let onPlay: (Video) -> Void
    let onLongPress: (Video) -> Void

    private func crossSeasonEdge(_ direction: MoveCommandDirection, from episode: Video) {
        let episodes = model.episodes
        let forward: Bool
        switch direction {
        case .right where episode.id == episodes.last?.id: forward = true
        case .left where episode.id == episodes.first?.id: forward = false
        default: return
        }
        guard Date().timeIntervalSince(lastSeasonCrossing) > SeasonEdge.repeatGuard,
              let season = SeasonEdge.neighbour(of: model.selectedSeason, in: model.seasons, forward: forward)
        else { return }
        lastSeasonCrossing = Date()
        model.selectedSeason = season
        let target = forward ? model.episodes.first?.id : model.episodes.last?.id
        // After the row has rebuilt for the new season, so the focus memory does not take it back.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            focusedKey = target
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
            Text(L10n.text("detail.episodes", fallback: "Episodes"))
                .nuvioText(NuvioTextStyles.sectionTitle)
                .foregroundStyle(colors.textPrimary)
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)

            if model.seasons.count > 1, settings.layout.detailSeasonPostersEnabled,
               let posters = MetaDetailsViewModel.seasonPosterTabs(
                   seasons: model.seasons, meta: meta,
                   tmdb: settings.tmdb.useSeasonPosters ? model.tmdbSeasonPosters : [:]
               ) {
                SeasonPosterTabs(
                    seasons: model.seasons,
                    posters: posters,
                    label: { "Season \($0)" },
                    selection: Binding(get: { model.selectedSeason }, set: { model.selectedSeason = $0 })
                )
            } else if model.seasons.count > 1 {
                ChipRow(title: "Season") {
                    ForEach(model.seasons, id: \.self) { season in
                        NuvioChip(
                            label: "Season \(season)",
                            isSelected: model.selectedSeason == season,
                            action: { model.selectedSeason = season }
                        )
                    }
                }
            }

            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    let rewatched = rewatchedEpisodes
                    LazyHStack(spacing: NuvioTheme.components.row.itemSpacing) {
                        ForEach(model.episodes) { episode in
                            EpisodeCard(
                                video: episode,
                                fallbackImage: meta.backdropUrl,
                                isWatched: library.isWatched(
                                    videoId: episode.id,
                                    threshold: settings.watchedThreshold
                                ),
                                isRewatched: rewatched.contains(.init(season: episode.season ?? 0, episode: episode.episode ?? episode.number ?? 0)),
                                progress: library.progress(forVideoId: episode.id)?.fraction ?? 0,
                                blursUnwatched: settings.layout.blurUnwatchedEpisodes,
                                showsRating: settings.layout.detailRatingsVisibility.showsEpisodeRating(
                                    isWatched: library.isWatched(
                                        videoId: episode.id,
                                        threshold: settings.watchedThreshold
                                    )
                                ),
                                action: { onPlay(episode) },
                                onLongPress: { onLongPress(episode) },
                                focusBinding: $focusedKey
                            )
                            .id(episode.id)
                            .onMoveCommand { direction in crossSeasonEdge(direction, from: episode) }
                        }
                    }
                    .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
                    .padding(.vertical, NuvioTheme.spacing.sm)
                }
                .scrollClipDisabled()
                // Anchored where the rails anchor their focused card, so the episode in progress
                // sits in the same place on screen as every other row's current item. Re-run when
                // the episodes arrive, because a season enriched by TMDB replaces the whole list.
                .onChange(of: resumeEpisodeId, initial: true) { _, id in
                    bringIntoView(id, using: scroller)
                }
                .onChange(of: model.episodes.map(\.id), initial: true) { _, ids in
                    if let entry = entryEpisodeId, !didFocusEntry, ids.contains(entry) {
                        didFocusEntry = true
                        bringIntoView(entry, using: scroller)
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(120))
                            focusedKey = entry
                        }
                        return
                    }
                    bringIntoView(resumeEpisodeId, using: scroller)
                }
            }
        }
        // A season not visited yet opens on the episode in progress, where the row is scrolled.
        .railFocusMemory(
            $focusedKey, keys: model.episodes.map(\.id), preferred: resumeEpisodeId
        )
        .focusSection()
        // Cache the stills so the Continue Watching rail can show the episode the viewer
        // stopped on rather than the series backdrop.
        .onChange(of: model.episodes, initial: true) { _, episodes in
            for episode in episodes {
                library.cacheEpisodeThumbnail(episode.thumbnail, forVideoId: episode.id)
            }
        }
        // TMDB carries episode titles and stills for the seasons whose addon returned neither.
        // Fetched per season on selection rather than all at once: a long-running series would
        // otherwise mean twenty requests to fill a rail the viewer never scrolls to.
        .task(id: model.selectedSeason) {
            await model.enrichEpisodes(season: model.selectedSeason, settings: settings)
        }
    }

    private func bringIntoView(_ id: String?, using scroller: ScrollViewProxy) {
        guard let id, model.episodes.contains(where: { $0.id == id }) else { return }
        scroller.scrollTo(id, anchor: UnitPoint(x: NuvioTheme.layout.rowAnchor, y: 0.5))
    }
}

// MARK: - Trailers (port of TrailerSection)

struct TrailerItem: Identifiable, Hashable {
    let youTubeId: String
    let name: String?
    let kind: String?
    let language: String?
    /// An addon's direct trailer, played in the app rather than handed to YouTube.
    var directURL: String? = nil
    var thumbnail: String? = nil
    var description: String? = nil

    var id: String { directURL ?? youTubeId }

    /// Port of upstream's `localizedTrailerType` (1.2.0-beta.11, `40c50a1`): translate literal
    /// `"Trailer"` types into the viewer's language instead of showing untranslated English.
    static func localizedType(_ raw: String?, trailerLabel: String = L10n.text("detail.trailer")) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        if trimmed.caseInsensitiveCompare("Trailer") == .orderedSame {
            return trailerLabel
        }
        return trimmed.capitalized
    }

    var title: String {
        name?.nilIfBlank
            ?? Self.localizedType(kind)
            ?? L10n.text("detail.trailer")
    }

    var subtitle: String? {
        if let desc = description?.nilIfBlank { return desc }
        return [Self.localizedType(kind), language?.uppercased()].compactMap { $0 }.joined(separator: " • ").nilIfBlank
    }

    /// YouTube serves a still for any video id at a stable path, so a trailer row needs no
    /// extra metadata request to have artwork.
    var thumbnailURL: String {
        if let thumbnail = thumbnail?.nilIfBlank { return thumbnail }
        let id = TrailerLauncher.videoId(from: youTubeId) ?? youTubeId
        return "https://img.youtube.com/vi/\(id)/hqdefault.jpg"
    }
}

/// The landscape trailer rail from the Android detail screen.
///
/// The cards hand off to the YouTube app rather than playing in place: the ids are YouTube
/// watch ids and AVFoundation has no way to turn one into a stream. Android resolves them
/// through its own InnerTube extractor, which is the piece that would have to be ported for
/// playback to happen on this screen.
struct TrailerSection: View {
    /// The row's card focus, which `railFocusMemory` steers when D-pad travel enters it.
    @FocusState private var focusedKey: String?
    @Environment(\.nuvioColors) private var colors
    let trailers: [TrailerItem]
    let meta: Meta

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
            Text(L10n.text("detail.trailers"))
                .nuvioText(NuvioTextStyles.sectionTitle)
                .foregroundStyle(colors.textPrimary)
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: NuvioTheme.spacing.lg) {
                    ForEach(trailers) { trailer in
                        TrailerCard(trailer: trailer, meta: meta, focusBinding: $focusedKey)
                    }
                }
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
                .padding(.vertical, NuvioTheme.spacing.sm)
            }
            .scrollClipDisabled()
        }
        .railFocusMemory($focusedKey, keys: trailers.map { "\($0.id)" })
        .focusSection()
    }
}

private struct TrailerCard: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(Router.self) private var router
    let trailer: TrailerItem
    let meta: Meta
    var focusBinding: FocusState<String?>.Binding?

    private func play() {
        guard let url = trailer.directURL else {
            TrailerLauncher.open(youTubeId: trailer.youTubeId)
            return
        }
        // Empty ids and no IMDb id keep every tracker out of it; `isTrailer` keeps the rest.
        var request = PlaybackRequest(
            streamURL: url, title: meta.name, subtitleLine: trailer.title, streamName: trailer.title,
            filename: nil, headers: [:], contentId: "", contentType: "trailer", videoId: "",
            season: nil, episode: nil, poster: meta.poster, backdrop: meta.backdropUrl, logo: meta.logo,
            startFromBeginning: true, preview: nil, nextUp: nil
        )
        request.isTrailer = true
        router.play(request)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
            Button(action: play) {
                ZStack {
                    RemoteImage(url: trailer.thumbnailURL, contentMode: .fill) {
                        colors.backgroundCard
                    }
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: NuvioTheme.sizes.icons.xl))
                        .foregroundStyle(.white.opacity(0.92))
                        .shadow(color: .black.opacity(0.6), radius: dp(4))
                }
                .frame(width: dp(260), height: dp(146))
                .clipped()
            }
            .buttonStyle(NuvioCardButtonStyle(cornerRadius: NuvioTheme.spacing.md))
            .focusedIfAvailable(focusBinding, equals: "\(trailer.id)")

            Text(trailer.title)
                .nuvioText(NuvioTextStyles.metadata)
                .foregroundStyle(colors.textPrimary)
                .lineLimit(1)
            if let subtitle = trailer.subtitle {
                Text(subtitle)
                    .nuvioText(NuvioTypography.labelSmall)
                    .foregroundStyle(colors.textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(width: dp(260), alignment: .leading)
    }
}

// MARK: - Cast (port of CastSection)

struct CastSection: View {
    /// The row's card focus, which `railFocusMemory` steers when D-pad travel enters it.
    @FocusState private var focusedKey: String?
    @Environment(\.nuvioColors) private var colors
    @Environment(Router.self) private var router
    let members: [MetaCastMember]

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
            Text(L10n.text("detail.cast", fallback: "Cast"))
                .nuvioText(NuvioTextStyles.sectionTitle)
                .foregroundStyle(colors.textPrimary)
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: NuvioTheme.spacing.lg) {
                    ForEach(members.prefix(24)) { member in
                        CastMemberCard(member: member, focusBinding: $focusedKey) {
                            // Only TMDB-sourced members carry an id, and the detail screen is
                            // entirely TMDB-backed — a plain addon credit has nowhere to go.
                            guard let tmdbId = member.tmdbId else { return }
                            router.push(.castMember(CastRequest(
                                tmdbId: tmdbId, name: member.name, photo: member.photo
                            )))
                        }
                    }
                }
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
                .padding(.vertical, NuvioTheme.spacing.sm)
            }
            .scrollClipDisabled()
        }
        .railFocusMemory($focusedKey, keys: members.prefix(24).map { "\($0.id)" })
        .focusSection()
    }
}

private struct CastMemberCard: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(\.cardDepth) private var depth

    let member: MetaCastMember
    var focusBinding: FocusState<String?>.Binding?
    let action: () -> Void

    @State private var isFocused = false

    private var isNavigable: Bool { member.tmdbId != nil }

    var body: some View {
        VStack(spacing: NuvioTheme.spacing.sm) {
            Button(action: action) {
                RemoteImage(url: member.photo, contentMode: .fill) {
                    ZStack {
                        colors.backgroundCard
                        Image(systemName: "person.fill")
                            .font(.system(size: NuvioTheme.sizes.icons.xl))
                            .foregroundStyle(colors.textTertiary)
                    }
                }
                .frame(width: NuvioTheme.sizes.avatars.xl, height: NuvioTheme.sizes.avatars.xl)
                .background(colors.backgroundCard)
                .cardDepth(.cast, cornerRadius: NuvioTheme.sizes.avatars.xl / 2)
            }
            .buttonStyle(NuvioCardButtonStyle(cornerRadius: NuvioTheme.sizes.avatars.xl / 2))
            .focusedIfAvailable(focusBinding, equals: "\(member.id)")
            .onFocusChange { isFocused = $0 }
            // Credits keep their focus even with nowhere to go. Disabling them looks harmless
            // one card at a time, but an addon that supplies no TMDB ids — Cinemeta, for one —
            // disables every card in the row at once, and a row with nothing focusable in it is
            // a row the focus engine steps straight over: pressing Down past the episodes
            // landed on More like this and the cast could be seen but never reached. Select on
            // a credit with no id is already a no-op in `action`.

            Text(member.name)
                .nuvioText(NuvioTextStyles.metadata)
                .foregroundStyle(colors.textPrimary)
                .lineLimit(1)

            if let character = member.character?.nilIfBlank {
                Text(character)
                    .nuvioText(NuvioTypography.labelSmall)
                    .foregroundStyle(colors.textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(width: dp(140))
    }
}

// MARK: - Networks & studios

/// Logos from the TMDB enrichment, each opening that entity's catalogue.
struct CompanySection: View {
    /// The row's card focus, which `railFocusMemory` steers when D-pad travel enters it.
    @FocusState private var focusedKey: String?
    @Environment(\.nuvioColors) private var colors
    @Environment(Router.self) private var router

    let title: String
    let companies: [MetaCompany]
    let contentType: String
    /// Networks and production companies are different TMDB `discover` filters.
    let isNetwork: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
            Text(title)
                .nuvioText(NuvioTextStyles.sectionTitle)
                .foregroundStyle(colors.textPrimary)
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: NuvioTheme.spacing.lg) {
                    ForEach(companies) { company in
                        CompanyCard(company: company, focusBinding: $focusedKey) {
                            guard let tmdbId = company.tmdbId else { return }
                            router.push(.tmdbBrowse(TMDBBrowseRequest(
                                entity: isNetwork ? .network(tmdbId) : .company(tmdbId),
                                title: company.name,
                                contentType: contentType,
                                logo: company.logo
                            )))
                        }
                    }
                }
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
                .padding(.vertical, NuvioTheme.spacing.sm)
            }
            .scrollClipDisabled()
        }
        // Only the cards that can take focus: a company with no TMDB id is disabled.
        .railFocusMemory(
            $focusedKey, keys: companies.filter { $0.tmdbId != nil }.map { "\($0.id)" }
        )
        .focusSection()
    }
}

private struct CompanyCard: View {
    @Environment(\.nuvioColors) private var colors

    let company: MetaCompany
    var focusBinding: FocusState<String?>.Binding?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: NuvioTheme.spacing.sm) {
                if let logo = company.logo?.nilIfBlank {
                    RemoteImage(url: logo, contentMode: .fit) { Color.clear }
                        .frame(height: dp(44))
                        .padding(.horizontal, NuvioTheme.spacing.md)
                } else {
                    Text(company.name)
                        .nuvioText(NuvioTextStyles.cardTitle)
                        .foregroundStyle(colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, NuvioTheme.spacing.md)
                }
            }
            .frame(width: dp(180), height: dp(90))
            .background(colors.backgroundCard)
        }
        .buttonStyle(NuvioCardButtonStyle(cornerRadius: NuvioTheme.radii.md))
        .focusedIfAvailable(focusBinding, equals: "\(company.id)")
        .disabled(company.tmdbId == nil)
    }
}
