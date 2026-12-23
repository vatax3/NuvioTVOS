import SwiftUI

// MARK: - Poster card (port of ContentCard.kt)

struct ContentCard: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(\.posterMetrics) private var metrics
    @Environment(\.customPosterPattern) private var posterPattern
    @Environment(Router.self) private var router
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryBadgeStore.self) private var libraryBadges
    @Environment(SimklAccountStore.self) private var simklAccount

    let item: MetaPreview
    /// Left nil, the card reads it from the library (`LibraryStore.isTitleWatched`), as every
    /// upstream poster surface shows the badge: Home rows, collections, See All, search,
    /// Discover, the library, cast filmographies, More like this.
    var isWatched: Bool? = nil
    /// Rails may suppress the expansion locally (the Grid layout does); the viewer's Layout
    /// preference still has the final say.
    var allowsBackdropExpand: Bool = true
    var onFocus: ((MetaPreview) -> Void)?
    /// `.focused()` only has an effect on the focusable view itself, so callers hand the
    /// binding down to the card rather than wrapping it from outside.
    var focusBinding: FocusState<String?>.Binding?
    /// The value this card answers to in `focusBinding`; the title's `rowKey` unless the rail
    /// scopes it (see `RailFocusKey`).
    var focusKey: String?
    var action: () -> Void

    @State private var isFocused = false
    /// Set when a held Select opened the dialog, so the press that arrives on release is not
    /// also treated as "open this title". See `SelectHoldGate`.
    @State private var swallowsNextPress = false
    @State private var isExpanded = false
    @State private var logoFailed = false
    @State private var expandTask: Task<Void, Never>?

    /// The title with any custom poster applied, used for the artwork and nothing else.
    ///
    /// Deliberately not swapped in everywhere: the poster-options dialog and the library write
    /// take `item`, so what gets saved is the addon's own poster rather than a URL that depends
    /// on a service subscription still being valid.
    private var artworkItem: MetaPreview { item.withCustomPoster(pattern: posterPattern) }

    private var showLabels: Bool { metrics.showsLabels }
    private var backdropExpandEnabled: Bool { allowsBackdropExpand && metrics.backdropExpandEnabled }
    private var cornerRadius: CGFloat { metrics.cornerRadius }
    private var shape: PosterShape { metrics.resolvedShape(for: item.posterShape) }
    /// `always_show_landscape_clearlogo`, and only where there is a logo to draw: without one
    /// `expandedOverlay` falls back to the name, so this stays true and the card still says what
    /// it is. Landscape only — a logo over a portrait poster covers the art it identifies.
    private var showsLandscapeLogo: Bool {
        metrics.showsLandscapeLogo && shape == .landscape && !isExpanded
    }
    private var baseSize: CGSize { metrics.size(for: shape) }
    private var baseHeight: CGFloat { baseSize.height }

    private var expandedWidth: CGFloat { baseHeight * NuvioTheme.media.backdropAspectRatio }
    private var cardWidth: CGFloat { isExpanded ? expandedWidth : baseSize.width }
    /// A landscape rail already shows the backdrop, so it never falls back to the poster.
    private var imageURL: String? {
        if isExpanded || shape == .landscape {
            return artworkItem.backdropUrl ?? artworkItem.poster
        }
        return artworkItem.poster
    }

    /// The addon's own artwork, when a custom poster pattern replaced it. Only reachable if the
    /// replacement fails to load — see `RemoteImage.fallbackURL`.
    private var artworkFallbackURL: String? {
        guard posterPattern.isEmpty == false else { return nil }
        return artworkItem.rawPosterUrl
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                if swallowsNextPress {
                    swallowsNextPress = false
                    return
                }
                action()
            }) {
                artwork
            }
            .buttonStyle(NuvioCardButtonStyle(cornerRadius: cornerRadius))
            // Library and watched state from anywhere a poster is drawn, which is the gesture
            // Android uses and the only route to removing a resume point. See
            // `PosterOptionsPolicy`.
            // Library and watched state from anywhere a poster is drawn, which is the gesture
            // Android uses and the only route to removing a resume point.
            .onSelectHold(isFocused: isFocused, swallowsNextPress: $swallowsNextPress) {
                router.posterOptions = .init(preview: item)
            }
            .accessibilityIdentifier("card.poster.\(item.id)")
            .accessibilityLabel(posterAccessibilityLabel)
            .accessibilityHint(L10n.text("accessibility.hold_for_options", fallback: "Hold Select for options"))
            .focusedIfAvailable(focusBinding, equals: focusKey ?? item.rowKey)
            .onFocusChange { focused in
                guard focused != isFocused else { return }
                isFocused = focused
                if focused {
                    onFocus?(item)
                    scheduleExpand()
                } else {
                    cancelExpand()
                }
            }

            // The logo treatment replaces the name rather than joining it: drawn in both
            // places, a landscape rail reads as every title being announced twice.
            if showLabels, !showsLandscapeLogo {
                labels
                    .padding(.top, NuvioTheme.spacing.sm)
                    .frame(width: cardWidth, alignment: .leading)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        .animation(NuvioMotion.mediumTween, value: isExpanded)
        .onDisappear { cancelExpand() }
    }

    private var posterAccessibilityLabel: String {
        var parts: [String] = [item.name]
        if let info = item.releaseLabel(fullDate: metrics.showsFullReleaseDate) { parts.append(info) }
        if metrics.showsRatings, let rating = item.imdbRating {
            parts.append(L10n.format("rating.value", fallback: "%@ out of 10", String(format: "%.1f", rating)))
        }
        if showsWatched {
            parts.append(L10n.text("accessibility.watched", fallback: "Watched"))
        } else if showsInLibrary {
            parts.append(L10n.text("accessibility.in_library", fallback: "In library"))
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Artwork

    private var artwork: some View {
        ZStack(alignment: .topTrailing) {
            RemoteImage(url: imageURL, fallbackURL: artworkFallbackURL, contentMode: .fill) {
                PosterPlaceholder()
            }
            .frame(width: cardWidth, height: baseHeight)
            .clipped()

            if isExpanded || showsLandscapeLogo {
                expandedOverlay
            }

            if showsWatched {
                watchedBadge
            } else if showsInLibrary {
                libraryBadge
            }
        }
        .frame(width: cardWidth, height: baseHeight)
        .background(colors.backgroundCard)
        .cardDepth(.poster, cornerRadius: cornerRadius)
    }

    private var expandedOverlay: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: [.clear, .black.opacity(0.76)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: dp(96))
            .frame(maxHeight: .infinity, alignment: .bottom)

            VStack(alignment: .leading, spacing: 0) {
                if let logo = item.logo?.nilIfBlank, !logoFailed {
                    RemoteImage(url: logo, contentMode: .fit, onFailure: { logoFailed = true }) {
                        Color.clear
                    }
                    .frame(height: NuvioTheme.spacing.xxxl, alignment: .leading)
                } else {
                    FocusMarqueeText(
                        text: item.name,
                        style: NuvioTextStyles.cardTitle,
                        color: .white,
                        isFocused: isFocused
                    )
                }
            }
            .frame(width: cardWidth * 0.75, alignment: .leading)
            .padding(.horizontal, NuvioTheme.spacing.md)
            .padding(.bottom, NuvioTheme.spacing.md)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
    }

    private var showsWatched: Bool {
        isWatched ?? library.isTitleWatched(item, threshold: settings.watchedThreshold)
    }

    /// Upstream's `LibraryMarker` (1.2.0-beta.6, adacacac6): a bookmark where the watched check
    /// goes, for a title in the library that is not watched. See `LibraryBadgeStore`.
    private var showsInLibrary: Bool {
        libraryBadges.contains(item, library: library, settings: settings, simkl: simklAccount)
    }

    private var libraryBadge: some View {
        Image(systemName: "bookmark.fill")
            .font(.system(size: dp(11), weight: .bold))
            .foregroundStyle(colors.secondary == ThemeColors.white.secondary ? .black : .white)
            .frame(width: dp(21), height: dp(21))
            .background(colors.secondary, in: Circle())
            .padding(.top, NuvioTheme.spacing.sm)
            .padding(.trailing, NuvioTheme.spacing.sm)
            // No label of its own: inside the card's button it would split the button's
            // accessibility element, as the watched check is careful not to.
            .accessibilityHidden(true)
    }

    private var watchedBadge: some View {
        Image(systemName: "checkmark")
            .font(.system(size: dp(13), weight: .bold))
            .foregroundStyle(colors.secondary == ThemeColors.white.secondary ? .black : .white)
            .frame(width: dp(21), height: dp(21))
            .background(colors.secondary, in: Circle())
            .padding(.top, NuvioTheme.spacing.sm)
            .padding(.trailing, NuvioTheme.spacing.sm)
    }

    // MARK: Labels

    @ViewBuilder
    private var labels: some View {
        if isExpanded {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.xs) {
                if !metaTokens.isEmpty {
                    Text(metaTokens.joined(separator: "  •  "))
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(1)
                }
                if let description = item.description?.nilIfBlank {
                    Text(description)
                        .nuvioText(NuvioTypography.bodySmall)
                        .foregroundStyle(colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                FocusMarqueeText(
                    text: item.name,
                    style: NuvioTextStyles.cardTitle,
                    color: colors.textPrimary,
                    isFocused: isFocused
                )
                if let info = item.releaseLabel(fullDate: metrics.showsFullReleaseDate) {
                    FocusMarqueeText(
                        text: info,
                        style: NuvioTextStyles.metadata,
                        color: colors.textSecondary,
                        isFocused: isFocused
                    )
                }
                if backdropExpandEnabled {
                    Spacer().frame(height: dp(15))
                }
            }
        }
    }

    private var metaTokens: [String] {
        var tokens: [String] = []
        if let info = item.releaseLabel(fullDate: metrics.showsFullReleaseDate) { tokens.append(info) }
        if metrics.showsRatings, let rating = item.imdbRating {
            tokens.append(String(format: "★ %.1f", rating))
        }
        if let runtime = item.runtime?.nilIfBlank { tokens.append(runtime) }
        if let genre = item.genres.first { tokens.append(genre) }
        return tokens
    }

    // MARK: Expand timing

    private func scheduleExpand() {
        guard backdropExpandEnabled, item.backdropUrl != nil else { return }
        cancelExpand()
        expandTask = Task {
            try? await Task.sleep(for: .seconds(max(0, metrics.backdropExpandDelay)))
            guard !Task.isCancelled, isFocused else { return }
            isExpanded = true
        }
    }

    private func cancelExpand() {
        expandTask?.cancel()
        expandTask = nil
        if isExpanded { isExpanded = false }
    }
}

// MARK: - Continue Watching card (port of ContinueWatchingSection)

struct ContinueWatchingCard: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(\.posterMetrics) private var metrics
    @Environment(\.customPosterPattern) private var posterPattern
    @Environment(Router.self) private var router

    let entry: ContinueWatchingEntry
    var style: ContinueWatchingCardStyle = .landscape
    /// `use_episode_thumbnails_in_cw`: prefer the episode still over the series artwork.
    var usesEpisodeThumbnail: Bool = true
    /// `blur_continue_watching_next_up`: hide the still for an episode not yet started.
    var blursNextUp: Bool = false
    var onFocus: ((MetaPreview) -> Void)?
    var focusBinding: FocusState<String?>.Binding?
    /// See `ContentCard.focusKey`.
    var focusKey: String?
    var action: () -> Void

    @State private var isFocused = false
    @State private var swallowsNextPress = false

    private var tokens: NuvioCardComponentTokens { NuvioTheme.components.continueWatchingCard }

    private var cardWidth: CGFloat {
        style == .landscape ? tokens.width : metrics.width
    }

    private var cardHeight: CGFloat {
        style == .landscape ? tokens.height : metrics.height
    }

    /// The rail draws the episode still where it has one, and that is the addon's own artwork
    /// whatever the pattern says — these services publish posters for titles, not for episodes.
    private var artworkPreview: MetaPreview {
        entry.preview.withCustomPoster(pattern: posterPattern)
    }

    private var artworkURL: String? {
        if usesEpisodeThumbnail, let thumbnail = entry.episodeThumbnail?.nilIfBlank {
            return thumbnail
        }
        return style == .landscape
            ? (artworkPreview.backdropUrl ?? artworkPreview.poster)
            : (artworkPreview.poster ?? artworkPreview.backdropUrl)
    }

    /// Only blur what the viewer has not begun — a resumed episode is not a spoiler — and only
    /// when the card shows that episode's still. Upstream's `continueWatchingShouldBlur`: the
    /// series' own backdrop or poster spoils nothing, including when an addon hands it over as
    /// the still of an episode that has none yet (1.2.0-beta.5, d3e3349b).
    private var shouldBlur: Bool {
        Self.blursArtwork(
            enabled: blursNextUp, isNextUp: entry.isNextUp, shown: artworkURL,
            thumbnail: entry.episodeThumbnail,
            seriesArtwork: [artworkPreview.backdropUrl, artworkPreview.poster, entry.preview.backdropUrl, entry.preview.poster]
        )
    }

    static func blursArtwork(
        enabled: Bool, isNextUp: Bool, shown: String?, thumbnail: String?, seriesArtwork: [String?]
    ) -> Bool {
        guard enabled, isNextUp,
              let thumbnail = thumbnail?.trimmingCharacters(in: .whitespaces).nilIfBlank,
              shown?.trimmingCharacters(in: .whitespaces) == thumbnail else { return false }
        return !seriesArtwork.contains { $0?.trimmingCharacters(in: .whitespaces) == thumbnail }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                if swallowsNextPress {
                    swallowsNextPress = false
                    return
                }
                action()
            }) {
                ZStack(alignment: .bottom) {
                    RemoteImage(
                        url: artworkURL,
                        fallbackURL: posterPattern.isEmpty ? nil : artworkPreview.rawPosterUrl,
                        contentMode: .fill
                    ) {
                        PosterPlaceholder()
                    }
                    .frame(width: cardWidth, height: cardHeight)
                    .clipped()
                    .spoilerBlur(active: shouldBlur, revealed: isFocused)

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.85)],
                        startPoint: .center,
                        endPoint: .bottom
                    )

                    VStack(alignment: .leading, spacing: NuvioTheme.spacing.xs) {
                        Spacer()
                        HStack(spacing: NuvioTheme.spacing.sm) {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: NuvioTheme.sizes.icons.md))
                                .foregroundStyle(.white)
                            if let episodeTitle = entry.episodeTitle {
                                Text(episodeTitle)
                                    .nuvioText(NuvioTextStyles.metadata)
                                    .foregroundStyle(.white.opacity(0.9))
                            }
                            Spacer()
                            Text(remainingLabel)
                                .nuvioText(NuvioTextStyles.metadata)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        WatchProgressBar(fraction: entry.progress.fraction)
                    }
                    .padding(tokens.contentPadding)
                }
                .frame(width: cardWidth, height: cardHeight)
                .background(colors.backgroundCard)
                .cardDepth(.continueWatching, cornerRadius: tokens.cornerRadius)
            }
            .buttonStyle(NuvioCardButtonStyle(cornerRadius: tokens.cornerRadius))
            // The rail this card sits in is the one the dialog exists for: a resume point could
            // be created from anywhere and removed from nowhere.
            .onSelectHold(isFocused: isFocused, swallowsNextPress: $swallowsNextPress) {
                router.posterOptions = .init(
                    preview: entry.preview,
                    isNextUpSuggestion: entry.isNextUp,
                    continueWatchingEpisode: entry.markableEpisode,
                    rewatchRun: entry.rewatchRun
                )
            }
            .accessibilityIdentifier("card.continue.\(entry.preview.id)")
            .accessibilityLabel(continueAccessibilityLabel)
            .accessibilityHint(L10n.text("accessibility.hold_for_options", fallback: "Hold Select for options"))
            .focusedIfAvailable(focusBinding, equals: focusKey ?? entry.preview.rowKey)
            .onFocusChange { focused in
                isFocused = focused
                if focused { onFocus?(entry.preview) }
            }

            VStack(alignment: .leading, spacing: 0) {
                FocusMarqueeText(
                    text: entry.preview.name,
                    style: NuvioTextStyles.cardTitle,
                    color: colors.textPrimary,
                    isFocused: isFocused
                )
            }
            .padding(.top, NuvioTheme.spacing.sm)
            .frame(width: cardWidth, alignment: .leading)
            .accessibilityHidden(true)
        }
        .frame(width: cardWidth, alignment: .leading)
    }

    private var continueAccessibilityLabel: String {
        var parts: [String] = [entry.preview.name]
        if let episodeTitle = entry.episodeTitle?.nilIfBlank { parts.append(episodeTitle) }
        if !remainingLabel.isEmpty { parts.append(remainingLabel) }
        return parts.joined(separator: ", ")
    }

    private var remainingLabel: String { entry.progress.remainingLabel }
}

// MARK: - Episode card (port of EpisodesSection cards)

struct EpisodeCard: View {
    @Environment(\.nuvioColors) private var colors

    let video: Video
    var fallbackImage: String?
    var isWatched: Bool = false
    /// Covered by the open Simkl rewatch run: upstream's `RewatchMarker`, beside the watched check.
    var isRewatched: Bool = false
    var progress: Double = 0
    /// `blur_unwatched_episodes`: the still stays hidden until the card is focused.
    var blursUnwatched: Bool = false
    /// `detail_imdb_ratings_visibility`: an episode score is a spoiler of its own, so the
    /// caller resolves the rule against this episode's watched state rather than the card.
    var showsRating: Bool = true
    var action: () -> Void
    /// Absent where the card is drawn outside a detail screen — the in-player episode list has
    /// no room for a dialog and nothing to open one against.
    var onLongPress: (() -> Void)?
    var focusBinding: FocusState<String?>.Binding?

    @State private var isFocused = false
    @State private var swallowsNextPress = false

    private var tokens: NuvioCardComponentTokens { NuvioTheme.components.episodeCard }

    private var shouldBlur: Bool { blursUnwatched && !isWatched && progress <= 0.01 }

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
            Button(action: {
                if swallowsNextPress {
                    swallowsNextPress = false
                    return
                }
                action()
            }) {
                ZStack(alignment: .bottomLeading) {
                    RemoteImage(url: video.thumbnail ?? fallbackImage, contentMode: .fill) {
                        PosterPlaceholder(systemImage: "tv")
                    }
                    .frame(width: tokens.width, height: tokens.width / NuvioTheme.media.thumbnailAspectRatio)
                    .clipped()
                    .spoilerBlur(active: shouldBlur, revealed: isFocused)

                    if progress > 0.01 {
                        WatchProgressBar(fraction: progress)
                            .padding(.horizontal, NuvioTheme.spacing.sm)
                            .padding(.bottom, NuvioTheme.spacing.sm)
                    }

                    if isWatched {
                        HStack(spacing: NuvioTheme.spacing.xs) {
                            if isRewatched {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: dp(12), weight: .bold))
                                    .foregroundStyle(colors.secondary == ThemeColors.white.secondary ? .black : .white)
                                    .frame(width: dp(21), height: dp(21))
                                    .background(colors.secondary, in: Circle())
                                    .accessibilityLabel(L10n.text("accessibility.rewatched", fallback: "Rewatched"))
                            }
                            Image(systemName: "checkmark")
                                .font(.system(size: dp(13), weight: .bold))
                                .foregroundStyle(colors.secondary == ThemeColors.white.secondary ? .black : .white)
                                .frame(width: dp(21), height: dp(21))
                                .background(colors.secondary, in: Circle())
                        }
                        .padding(NuvioTheme.spacing.sm)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
                .frame(width: tokens.width, height: tokens.width / NuvioTheme.media.thumbnailAspectRatio)
                .background(colors.backgroundCard)
                .cardDepth(.episode, cornerRadius: tokens.cornerRadius, fallbackBorderAlpha: 0.12)
            }
            .buttonStyle(NuvioCardButtonStyle(cornerRadius: tokens.cornerRadius))
            // The same gesture the poster carries, and it was broken the same way: until
            // `SelectHoldGate` the hold opened the episode instead. The only route to marking
            // an episode watched without playing it. See `EpisodeOptionsPolicy`.
            // Focus alone is not enough here: without a handler — the in-player episode list —
            // there is nothing to open, and swallowing the press would make the card inert.
            .onSelectHold(
                isFocused: isFocused && onLongPress != nil,
                swallowsNextPress: $swallowsNextPress
            ) { onLongPress?() }
            .focusedIfAvailable(focusBinding, equals: video.id)
            .onFocusChange { isFocused = $0 }
            .accessibilityLabel(episodeAccessibilityLabel)
            .accessibilityHint(onLongPress != nil ? L10n.text("accessibility.hold_for_options", fallback: "Hold Select for options") : "")

            VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    if let episode = video.episode {
                        Text("\(episode)")
                            .nuvioText(NuvioTextStyles.metadata)
                            .foregroundStyle(colors.secondary)
                    }
                    FocusMarqueeText(
                        text: video.displayTitle,
                        style: NuvioTextStyles.cardTitle,
                        color: colors.textPrimary,
                        isFocused: isFocused
                    )
                }
                if let overview = video.displayOverview?.nilIfBlank {
                    Text(overview)
                        .nuvioText(NuvioTypography.bodySmall)
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                // Runtime on the leading edge, air date on the trailing one — the same metadata
                // row Android draws under an episode. The date was the piece missing entirely:
                // `released` was parsed, used to decide whether an episode had aired, and never
                // shown, so a season of unaired episodes looked no different from an aired one.
                if video.runtime?.nilIfBlank != nil || video.releaseLabel != nil
                    || (showsRating && video.displayRating != nil) {
                    HStack(spacing: NuvioTheme.spacing.md) {
                        if let runtime = video.runtime?.nilIfBlank {
                            Label(runtime, systemImage: "clock")
                                .labelStyle(.titleAndIcon)
                                .nuvioText(NuvioTypography.bodySmall)
                                .foregroundStyle(colors.textTertiary)
                        }
                        // The addon's own `videos[].rating` when it publishes one, TMDB's score
                        // otherwise. Android prefers a third source — an IMDb figure from a
                        // service whose address is a build secret in its public source — and
                        // falls back to the addon exactly as this does.
                        if showsRating, let rating = video.displayRating {
                            Label(String(format: "%.1f", rating), systemImage: "star.fill")
                                .labelStyle(.titleAndIcon)
                                .nuvioText(NuvioTypography.bodySmall)
                                .foregroundStyle(colors.textTertiary)
                        }
                        Spacer(minLength: NuvioTheme.spacing.sm)
                        if let released = video.releaseLabel {
                            Text(released)
                                .nuvioText(NuvioTypography.bodySmall)
                                .foregroundStyle(colors.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }
            }
            .frame(width: tokens.width, alignment: .leading)
            .accessibilityHidden(true)
        }
        .frame(width: tokens.width, alignment: .leading)
    }

    private var episodeAccessibilityLabel: String {
        var parts: [String] = []
        if let episode = video.episode {
            parts.append(L10n.format("accessibility.episode_number", fallback: "Episode %@", "\(episode)"))
        }
        parts.append(video.displayTitle)
        if let runtime = video.runtime?.nilIfBlank { parts.append(runtime) }
        if showsRating, let rating = video.displayRating {
            parts.append(L10n.format("rating.value", fallback: "%@ out of 10", String(format: "%.1f", rating)))
        }
        if isWatched {
            parts.append(L10n.text(isRewatched ? "accessibility.rewatched" : "accessibility.watched", fallback: isRewatched ? "Rewatched" : "Watched"))
        } else if progress > 0.01 {
            parts.append("\(Int((progress * 100).rounded()))%")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Skeleton

struct PosterSkeletonRow: View {
    @Environment(\.posterMetrics) private var metrics
    var count: Int = 8
    var showsTitle: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.components.row.titleBottomSpacing) {
            if showsTitle {
                ShimmerView()
                    .frame(width: dp(180), height: dp(24))
                    .clipShape(RoundedRectangle(cornerRadius: NuvioTheme.components.skeletonCornerRadius))
                    .padding(.leading, NuvioTheme.components.row.horizontalPadding)
            }
            HStack(spacing: NuvioTheme.components.row.itemSpacing) {
                ForEach(0..<count, id: \.self) { _ in
                    ShimmerView()
                        .frame(width: metrics.width, height: metrics.height)
                        .clipShape(RoundedRectangle(cornerRadius: metrics.cornerRadius))
                }
            }
            .padding(.leading, NuvioTheme.components.row.horizontalPadding)
        }
    }
}
