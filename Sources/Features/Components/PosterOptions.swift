import SwiftUI

/// What a long press on a poster offers.
///
/// Android TV puts library and watched state behind this one gesture, reachable from every rail
/// and every grid. It matters more here than the feature list suggests: without it, a resume
/// point could be created from anywhere and removed from nowhere — `LibraryStore.clearProgress`
/// existed for releases with no caller in the interface at all.
enum PosterOptionsPolicy {
    /// The identifier each row carries, named here rather than written out in the test so a
    /// rename cannot leave the test passing against nothing.
    ///
    /// Rows only — deliberately no identifier on the container. One there propagates to every
    /// descendant and *overrides* theirs, so the whole dialog answered to a single name and
    /// none of the rows answered to their own.
    static func identifier(for action: Action) -> String { "posterOptions.\(action.rawValue)" }

    enum Action: String, Identifiable, Hashable, CaseIterable {
        case addToLibrary
        case removeFromLibrary
        case markWatched
        case markEpisodeWatched
        case markUnwatched
        case removeFromContinueWatching
        case dismissNextUp
        case manageLists
        case openDetails

        var id: String { rawValue }

        var systemImage: String {
            switch self {
            case .addToLibrary: return "plus"
            case .removeFromLibrary: return "checkmark"
            case .markWatched, .markEpisodeWatched: return "eye.fill"
            case .markUnwatched: return "eye.slash"
            case .removeFromContinueWatching: return "xmark"
            case .dismissNextUp: return "bell.slash"
            case .manageLists: return "list.bullet"
            case .openDetails: return "info.circle"
            }
        }

        /// Whether choosing it undoes something the viewer built up, which the dialog marks so
        /// the destructive entry is not one indistinguishable row among six.
        var isDestructive: Bool {
            self == .removeFromLibrary || self == .removeFromContinueWatching
                || self == .markUnwatched || self == .dismissNextUp
        }
    }

    struct Context: Equatable {
        var type: ContentType
        /// Not a show: marked watched as one item, as a film is (`MetaPreview.isWatchedAsOneItem`).
        var isWatchedAsOneItem: Bool = false
        var isInLibrary: Bool
        var isWatched: Bool
        /// Whether the title has a resume point — which is what makes it removable.
        var hasProgress: Bool
        /// Whether this card is a *suggestion* rather than something part-watched, which is the
        /// only case where "stop offering this" means anything.
        var isNextUpSuggestion: Bool = false
        /// Whether this series' episodes are known — cached, or fetchable from an installed
        /// addon. Meaningless for a film, which is its own episode.
        var canWalkEpisodes: Bool = false
        /// Whether the viewer has Trakt lists of their own to file this into. Without any, the
        /// row would open a dialog saying "no lists".
        var hasTraktLists: Bool = false
        /// Set for a Continue Watching card of a series: whether its episode may be marked
        /// watched (it has aired). Nil everywhere else.
        var continueWatchingEpisodeAired: Bool? = nil
    }

    /// The rows, in the order they are drawn.
    ///
    /// Watched was films-only for six releases because marking a series meant enumerating its
    /// episodes and nothing enumerated them. `SeriesWatchedWalk` does now, so the row is offered
    /// for both — but only when the episodes are actually known: an empty list is a series
    /// nobody has opened yet, not a series with no episodes, and a row that reports success
    /// having marked nothing is the thing the films-only rule was avoiding.
    static func actions(for context: Context) -> [Action] {
        var actions: [Action] = [context.isInLibrary ? .removeFromLibrary : .addToLibrary]

        if context.type == .series, let aired = context.continueWatchingEpisodeAired {
            // A Continue Watching card stands for one episode, so that is what it marks — as
            // upstream's card does since 1.1.0-beta.10. The series-wide row here marked every
            // episode of a show the viewer is in the middle of, one press from the rail.
            if aired { actions.append(.markEpisodeWatched) }
        } else if context.isWatchedAsOneItem || context.canWalkEpisodes {
            actions.append(context.isWatched ? .markUnwatched : .markWatched)
        }
        if context.hasTraktLists {
            actions.append(.manageLists)
        }
        if context.isNextUpSuggestion {
            // Nothing has been watched of it, so there is no resume point to remove — what the
            // viewer wants gone is the suggestion.
            actions.append(.dismissNextUp)
        } else if context.hasProgress {
            actions.append(.removeFromContinueWatching)
        }
        actions.append(.openDetails)
        return actions
    }
}

/// The title a long press was made on. Identifiable so the presentation is driven by the item
/// rather than a boolean plus a separate payload, which would flicker the wrong poster's name
/// during the dismissal animation.
struct PosterOptionsRequest: Identifiable, Hashable {
    var preview: MetaPreview
    /// Set by the Continue Watching rail for a row it projected rather than one the viewer
    /// started. Only those can be dismissed — there is no resume point to remove.
    var isNextUpSuggestion: Bool = false
    /// The episode a Continue Watching card stands for. Nil from every other surface.
    var continueWatchingEpisode: Episode? = nil
    /// The Simkl rewatch run a Continue Watching card follows, when it does.
    var rewatchRun: RewatchRunPosition? = nil
    var id: String { preview.rowKey }

    struct Episode: Hashable {
        var videoId: String
        var season: Int
        var episode: Int
        var hasAired: Bool
    }
}

struct PosterOptionsDialog: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    @Environment(AddonStore.self) private var addons
    @Environment(RemoteProgressService.self) private var remoteProgress
    @Environment(SimklAccountStore.self) private var simklAccount
    /// Its own instance: the service is per-screen state elsewhere too, and the dialog
    /// outlives none of its writes — each one is fired and reported by `lastResult` nowhere.
    @State private var tracking = TrackingWriteService()
    @State private var showsListPicker = false
    /// Set when a removal would destroy something on the tracking account. See
    /// `TrackingRemovalImpact` — only Simkl earns this, and it is checked against our own writes.
    @State private var pendingRemoval: TrackingProviderId?

    let request: PosterOptionsRequest
    let onDismiss: () -> Void

    @FocusState private var focused: PosterOptionsPolicy.Action?

    private var preview: MetaPreview { request.preview }

    private var context: PosterOptionsPolicy.Context {
        .init(
            type: preview.type,
            isWatchedAsOneItem: preview.isWatchedAsOneItem,
            isInLibrary: library.isInLibrary(preview),
            isWatched: isWatched,
            hasProgress: hasProgress,
            isNextUpSuggestion: request.isNextUpSuggestion,
            canWalkEpisodes: SeriesWatchedWalk.canWalk(cachedEpisodes),
            hasTraktLists: settings.connectedTrackingProviders.contains(.trakt)
                && preview.imdbId?.nilIfBlank != nil,
            continueWatchingEpisodeAired: request.continueWatchingEpisode?.hasAired
        )
    }

    /// Read from the cache rather than fetched. Deciding which rows to draw cannot wait on an
    /// addon, and a row that appears a second after the dialog did is worse than one that does
    /// not appear — the viewer has already started moving down the list.
    private var cachedEpisodes: [SeriesEpisodeRef] {
        preview.isWatchedAsOneItem ? [] : (library.seriesEpisodes[preview.id] ?? [])
    }

    /// For a film, whether it was watched. For a series, whether every aired episode was — which
    /// is what decides between offering "mark watched" and "mark unwatched".
    private var isWatched: Bool {
        guard !preview.isWatchedAsOneItem else {
            return library.isWatched(videoId: preview.id, threshold: settings.watchedThreshold)
        }
        let aired = SeriesWatchedWalk.episodesToMark(in: cachedEpisodes)
        guard !aired.isEmpty else { return false }
        return aired.allSatisfy {
            library.isWatched(videoId: $0.videoId, threshold: settings.watchedThreshold)
        }
    }

    /// A series is in Continue Watching through whichever episode is in flight, so the removal
    /// has to look at the whole title rather than a single video id.
    private var hasProgress: Bool {
        preview.isWatchedAsOneItem
            ? library.progress(forVideoId: preview.id) != nil
            : library.continueWatching(threshold: settings.watchedThreshold)
                .contains { $0.preview.id == preview.id }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
                header

                VStack(alignment: .leading, spacing: NuvioTheme.spacing.xs) {
                    ForEach(PosterOptionsPolicy.actions(for: context)) { action in
                        row(action)
                    }
                }
            }
            .padding(NuvioTheme.spacing.xl)
            .frame(width: dp(360), alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NuvioTheme.radii.xl, style: .continuous)
                    .fill(colors.backgroundElevated)
            )
        }
        .focusSection()
        .onExitCommand(perform: onDismiss)
        .onAppear { focused = PosterOptionsPolicy.actions(for: context).first }
        .overlay {
            if showsListPicker {
                TraktListPicker(preview: preview, onDismiss: onDismiss)
            }
        }
        .alert(
            pendingRemoval.map { TrackingRemovalImpact.prompt(title: preview.name, provider: $0) } ?? "",
            isPresented: .init(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            )
        ) {
            Button(L10n.text("poster_options.keep_it", fallback: "Keep it"), role: .cancel) { pendingRemoval = nil }
            Button("Remove", role: .destructive) { confirmRemoval() }
        } message: {
            if let provider = pendingRemoval, let caution = TrackingRemovalImpact.caution(provider: provider) {
                Text(caution)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
            Text(preview.name)
                .nuvioText(NuvioTypography.headlineLarge)
                .foregroundStyle(colors.textPrimary)
                .lineLimit(2)

            if let subtitle = preview.releaseInfo?.nilIfBlank {
                Text(subtitle)
                    .nuvioText(NuvioTextStyles.bodyCompact)
                    .foregroundStyle(colors.textSecondary)
            }
        }
    }

    private func row(_ action: PosterOptionsPolicy.Action) -> some View {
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
        .accessibilityIdentifier(PosterOptionsPolicy.identifier(for: action))
    }

    private func label(_ action: PosterOptionsPolicy.Action) -> String {
        switch action {
        case .addToLibrary: return L10n.text("poster_options.add_to_library")
        case .removeFromLibrary: return L10n.text("poster_options.remove_from_library")
        case .markWatched: return L10n.text("poster_options.mark_watched")
        case .markEpisodeWatched:
            guard let episode = request.continueWatchingEpisode else {
                return L10n.text("poster_options.mark_watched")
            }
            return L10n.format(
                "poster_options.mark_episode_watched", fallback: "Mark %@ watched",
                String(format: "S%02dE%02d", episode.season, episode.episode)
            )
        case .markUnwatched: return L10n.text("poster_options.mark_unwatched")
        case .removeFromContinueWatching: return L10n.text("poster_options.remove_from_continue_watching")
        case .dismissNextUp: return L10n.text("poster_options.dismiss_next_up")
        case .manageLists: return L10n.text("poster_options.manage_lists", fallback: "Trakt lists…")
        case .openDetails: return L10n.text("poster_options.go_to_details")
        }
    }

    private func perform(_ action: PosterOptionsPolicy.Action) {
        switch action {
        case .addToLibrary, .removeFromLibrary:
            let destination = TrackingWrites.remoteDestination(
                librarySource: settings.tracking.librarySourceMode,
                connected: settings.connectedTrackingProviders
            )
            // Removing on Simkl calls `sync/history/remove`, which erases every episode marked
            // watched there. That is not something to do on one press of a long-press menu.
            if action == .removeFromLibrary,
               TrackingRemovalImpact.requiresConfirmation(removingFrom: destination) {
                pendingRemoval = destination
                return
            }
            library.toggleLibrary(preview)
            let added = library.isInLibrary(preview)
            Task { await tracking.library(preview, added: added, settings: settings) }

        case .markWatched, .markUnwatched:
            let watched = action == .markWatched
            if !preview.isWatchedAsOneItem {
                Task { await markSeries(watched: watched) }
            } else {
                markMovie(watched: watched)
            }

        case .markEpisodeWatched:
            if let episode = request.continueWatchingEpisode {
                Task { await markEpisode(episode) }
            }

        case .removeFromContinueWatching:
            // By content id rather than video id: for a series the resume point sits on an
            // episode the viewer never named, and removing the row means removing all of them.
            library.clearProgress(contentId: preview.id)
            // And on the service too, when that is where progress comes from. Local-only, the
            // next sync adopted the remote point back and the row returned.
            Task {
                await remoteProgress.removeRemoteProgress(
                    contentId: preview.imdbId?.nilIfBlank ?? preview.id, settings: settings
                )
            }

        case .dismissNextUp:
            if let run = request.rewatchRun {
                // A run card is the account's run: removing it closes the run on Simkl
                // (`closeRunningRewatchFor`), and no dismissal is saved — a later run of the
                // series must still show. The card stays until the account says it is closed.
                Task { await closeRewatchRun(run) }
            } else {
                settings.layout.dismissedNextUpKeys = NextUpDismissal.adding(
                    contentId: preview.id, to: settings.layout.dismissedNextUpKeys
                )
            }

        case .manageLists:
            // The picker replaces this dialog rather than stacking on it: two overlays deep, the
            // focus engine has no obvious way back and Menu closes the wrong one.
            showsListPicker = true
            return

        case .openDetails:
            router.openDetail(preview)
        }
        onDismiss()
    }

    /// Marks or clears every episode of a series.
    ///
    /// The remote half is one call, not one per episode: both Trakt and Simkl take a show with no
    /// season or episode to mean the whole run, and forty round trips to say what one says would
    /// be forty chances to half-fail.
    private func markSeries(watched: Bool) async {
        let episodes = await SeriesEpisodeCatalogue.episodes(
            forContentId: preview.id, library: library, addons: addons
        )
        guard SeriesWatchedWalk.canWalk(episodes) else { return }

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

    /// Closes every running session of the run, each on its own Simkl item, then reads the account.
    private func closeRewatchRun(_ run: RewatchRunPosition) async {
        let tracking = settings.tracking
        let writer = SimklRewatchWriter(clientId: tracking.simklClientId, token: tracking.simklAccessToken)
        for session in SimklRewatchRuns.runningSessions(of: run.contentId, in: simklAccount.snapshot.rewatchSessions) {
            guard let media = session.media, let id = session.rewatchId else { continue }
            _ = await writer.close(media: media, rewatchId: id)
        }
        await simklAccount.refresh(tracking: tracking, force: true)
    }

    /// Marks the one episode a Continue Watching card stands for, locally and on the tracking
    /// service, the same write the episode list makes.
    private func markEpisode(_ episode: PosterOptionsRequest.Episode) async {
        let duration = library.progress(forVideoId: episode.videoId)?.durationSeconds ?? 1
        library.markWatched(
            contentId: preview.id,
            contentType: preview.rawType,
            videoId: episode.videoId,
            season: episode.season,
            episode: episode.episode,
            duration: max(duration, 1)
        )
        // A run card moves on at once (`optimisticRewatchRunFor`), stamped after the local mark so
        // the run stays the newer position; the mark itself goes to Simkl as a rewatch.
        if let run = request.rewatchRun {
            simklAccount.advanceOptimistically(run, toSeason: episode.season, episode: episode.episode)
        }
        guard let imdb = preview.imdbId?.nilIfBlank else { return }
        await tracking.watched(
            imdbId: imdb,
            trackingIds: preview.trackingIds,
            title: preview.name,
            year: preview.year,
            type: preview.type,
            season: episode.season,
            episode: episode.episode,
            videoId: episode.videoId,
            numbering: .init(contentId: preview.id, library: library, addons: addons),
            removing: false,
            simklAccount: simklAccount,
            settings: settings
        )
    }

    /// The removal the viewer just agreed to, with the warning already shown.
    private func confirmRemoval() {
        pendingRemoval = nil
        library.toggleLibrary(preview)
        let added = library.isInLibrary(preview)
        Task { await tracking.library(preview, added: added, settings: settings) }
        onDismiss()
    }

    private func markMovie(watched: Bool) {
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
