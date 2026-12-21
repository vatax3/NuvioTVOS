import SwiftUI

struct HomeView: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AddonStore.self) private var addons
    @Environment(LibraryStore.self) private var library
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    @Environment(RemoteProgressService.self) private var remoteProgress
    @Environment(SimklAccountStore.self) private var simklAccount
    @Environment(MediaServerStore.self) private var mediaServers
    @Environment(CalendarStore.self) private var calendar
    @Environment(NuvioAccountStore.self) private var account
    @Environment(ProfileStore.self) private var profiles

    @State private var model = HomeViewModel()

    /// True while the only thing on screen is the spinner, which offers nothing to focus.
    private var isShowingSpinner: Bool {
        (model.isInitialLoading || addons.isRefreshing) && model.rows.allSatisfy(\.items.isEmpty)
    }

    var body: some View {
        Group {
            if isShowingSpinner {
                NuvioLoadingView(message: L10n.text("home.loading", fallback: "Loading catalogs…"))
            } else if let error = model.loadError, model.rows.isEmpty {
                EmptyStateView(
                    systemImage: "puzzlepiece.extension",
                    title: L10n.text("home.empty", fallback: "Nothing to show yet"),
                    message: error,
                    actionTitle: L10n.text("home.open_addons", fallback: "Open Addon Manager"),
                    action: { router.push(.addonManager) }
                )
            } else {
                layout
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(colors.background)
        .task(id: addons.catalogSignature) {
            await model.load(addonStore: addons, presentation: settings.catalogPresentation)
        }
        // TMDB's fields for the title on the hero, when TMDB is on for this layout.
        .task(id: model.heroEnrichmentKey(settings: settings) ?? "off") {
            await model.enrichHero(settings: settings)
        }
        .task(id: mediaServers.revision) {
            await mediaServers.refreshHomeShelves()
        }
        // Continue Watching from a tracking account rather than the Nuvio account, when that is
        // what the viewer asked for and it is connected. A no-op otherwise.
        .task(id: settings.effectiveWatchProgressSource) {
            await remoteProgress.refreshIfNeeded(settings: settings, library: library, addons: addons)
            // Upstream's rewatch runs, read from the account (`SimklAccountStore`); a no-op while
            // rewatches are off.
            await simklAccount.refresh(tracking: settings.tracking)
            await remoteProgress.enrichContinueWatching(
                library.continueWatching(
                    threshold: settings.watchedThreshold,
                    withinDays: settings.tracking.continueWatchingDaysCap,
                    nextUp: settings.nextUpOptions
                ),
                settings: settings,
                library: library
            )
        }
        // Library premieres (`observeLibraryPremiereRefresh`): five seconds after Home settles,
        // the never-started library series whose schedule is due are looked up.
        .task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, settings.layout.showPremieresInContinueWatching else { return }
            calendar.activate(CalendarSources.scope(account: account, profiles: profiles))
            let due = calendar.premiereRefreshIds(CalendarSources.premiereCandidates(library: library, simkl: simklAccount))
            calendar.refresh({ [library, simklAccount, calendar, addons, account, profiles] in
                CalendarSources.context(
                    library: library, simkl: simklAccount, calendar: calendar,
                    addons: addons, account: account, profiles: profiles
                )
            }, only: due)
        }
        // Artwork for rows that arrived without any — account sync, MDBList. Keyed on what is
        // missing, so a pull that brings new titles fetches theirs and nothing runs otherwise.
        .task(id: missingPreviewSignature) {
            guard !missingPreviewSignature.isEmpty else { return }
            await remoteProgress.hydrateMissingPreviews(settings: settings, library: library, addons: addons)
        }
        // The episode cache was only ever filled by opening a detail screen, which left Next Up
        // unable to project a series the viewer started from a rail and never opened. Bounded:
        // the ones that matter are at the front of the rail. See `SeriesEpisodeCatalogue`.
        .task(id: continueWatchingSignature) {
            await SeriesEpisodeCatalogue.seed(
                contentIds: library.continueWatching(
                    threshold: settings.watchedThreshold,
                    withinDays: settings.tracking.continueWatchingDaysCap,
                    nextUp: settings.nextUpOptions
                )
                .filter { $0.preview.type == .series }
                .map(\.preview.id),
                library: library,
                addons: addons
            )
        }
        .onChange(of: settings.catalogPresentation) { _, presentation in
            model.apply(presentation: presentation)
        }
        .onChange(of: settings.layout.heroCatalogKeys, initial: true) { _, keys in
            model.heroCatalogKeys = Set(keys)
        }
        .onChange(of: isShowingSpinner, initial: true) { _, spinning in
            router.contentHasFocusableViews = !spinning
        }
        .onDisappear { router.contentHasFocusableViews = true }
    }

    private var missingPreviewSignature: String {
        library.progressMissingPreviews(
            threshold: settings.watchedThreshold,
            withinDays: settings.tracking.continueWatchingDaysCap
        )
        .map { "\($0.contentType)|\($0.contentId)" }
        .joined(separator: ",")
    }

    /// Changes when the set of series in Continue Watching does, so the seed runs on a new one
    /// rather than on every redraw.
    private var continueWatchingSignature: String {
        library.continueWatching(
            threshold: settings.watchedThreshold,
            withinDays: settings.tracking.continueWatchingDaysCap,
            nextUp: settings.nextUpOptions
        )
        .filter { $0.preview.type == .series }
        .map(\.preview.id)
        .joined(separator: "|")
    }

    @ViewBuilder
    private var layout: some View {
        switch settings.layout.selectedLayout {
        case .modern: ModernHomeContent(model: model)
        case .classic: ClassicHomeContent(model: model)
        case .grid: GridHomeContent(model: model)
        }
    }
}

// MARK: - Shared rail list

/// The rail stack shared by all three home layouts.
struct HomeRailList: View {
    @Environment(LibraryStore.self) private var library
    @Environment(CalendarStore.self) private var calendar
    @Environment(SimklAccountStore.self) private var simkl
    @Environment(MediaServerStore.self) private var mediaServers
    @Environment(CollectionStore.self) private var collections
    @Environment(AddonStore.self) private var addons
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router

    let model: HomeViewModel
    var allowsBackdropExpand: Bool = true

    @FocusState private var focusedCardKey: String?
    @State private var didClaimInitialFocus = false
    @State private var railFocusGeneration = 0
    /// Bumped when an episode airs, so the rail is worked out again against the new time.
    @State private var releaseTick = 0

    /// The Continue Watching rail and, with "Separate Upcoming Row", the row of episodes that have
    /// not aired.
    private var continueWatchingRows: (main: [ContinueWatchingEntry], upcoming: [ContinueWatchingEntry]) {
        // Gated here rather than at the row, so the rail is also absent from the focus order
        // and from `firstCardKey` — a hidden row that still takes the first press is worse than
        // no setting at all.
        guard settings.layout.continueWatchingEnabled else { return ([], []) }
        _ = releaseTick
        let mode = settings.layout.continueWatchingSortMode
        return LibraryStore.splitUpcoming(
            library.continueWatching(
                threshold: settings.watchedThreshold,
                sort: mode,
                withinDays: settings.tracking.continueWatchingDaysCap,
                nextUp: settings.nextUpOptions,
                // `show_premieres_in_cw` (1.2.0-beta.6) off: no premiere cards at all.
                premieres: settings.layout.showPremieresInContinueWatching
                    ? CalendarSources.premiereEntries(calendar: calendar, library: library, simkl: simkl, settings: settings)
                    : []
            ),
            mode: mode
        )
    }

    private var continueWatching: [ContinueWatchingEntry] { continueWatchingRows.main }
    private var upcomingContinueWatching: [ContinueWatchingEntry] { continueWatchingRows.upcoming }

    private static let continueScope = "continue"
    private static let upcomingScope = "upcoming"

    /// Every rail's focus keys, top to bottom, in the order `rails` lays them out — scoped per
    /// rail, since one title can sit in several (`RailFocusKey`). Empty rails are left out.
    private var railKeys: [[String]] {
        let continueRows = continueWatchingRows
        var rails: [[String]] = [
            continueRows.main.map { RailFocusKey.make(Self.continueScope, $0.preview.rowKey) },
            continueRows.upcoming.map { RailFocusKey.make(Self.upcomingScope, $0.preview.rowKey) }
        ]
        for collection in pinnedCollections {
            rails.append(collection.folders.map { RailFocusKey.make(collection.homeRowKey, $0.id) })
        }
        for row in displayRows {
            switch row {
            case .catalog(let catalog):
                rails.append(catalog.items.map { RailFocusKey.make(catalog.id, $0.rowKey) })
            case .collection(let collection):
                rails.append(collection.folders.map { RailFocusKey.make(collection.homeRowKey, $0.id) })
            }
        }
        return rails.filter { !$0.isEmpty }
    }

    /// The card that should own focus when Home first has something to show — Continue
    /// Watching wins when present, then whatever leads the rails.
    private var firstCardKey: String? { railKeys.first?.first }

    /// Back on Home, one step at a time (#6): to the start of the rail focus is in, then to the
    /// first card of the top rail, then — from there, or with focus out of the rails — it is not
    /// handled and the app leaves. Close to the Apple TV and Netflix apps, and a press that never
    /// touches the sidebar.
    private func backAction(using scroller: ScrollViewProxy) -> (() -> Void)? {
        guard let focused = focusedCardKey else { return nil }
        let rails = railKeys
        guard let rail = rails.first(where: { $0.contains(focused) }),
              let railStart = rail.first
        else { return nil }
        if focused != railStart {
            return { moveFocus(to: railStart, using: scroller, scrollingToTop: false) }
        }
        guard let top = rails.first?.first, !rails[0].contains(focused) else { return nil }
        return {
            // Back at the top is a fresh start: every rail forgets where it was left, or the
            // first would pull focus on to the card it was last left on.
            railFocusGeneration += 1
            moveFocus(to: top, using: scroller, scrollingToTop: true)
        }
    }

    /// The card may not be in the tree — rails and the stack around them are lazy — so the
    /// screen scrolls to it first and focus follows once it exists, retried the same way as the
    /// launch claim below.
    private func moveFocus(to key: String, using scroller: ScrollViewProxy, scrollingToTop: Bool) {
        withAnimation {
            if scrollingToTop {
                scroller.scrollTo(Self.topAnchor, anchor: .top)
            }
            scroller.scrollTo(key)
        }
        Task { @MainActor in
            for delay in [50, 150, 250, 400, 600] {
                try? await Task.sleep(for: .milliseconds(delay))
                if focusedCardKey == key { return }
                focusedCardKey = key
            }
        }
    }

    /// Pinned collections lead the screen, ahead of every catalogue; the rest follow them.
    /// `CollectionStore.homePlacement` carries the rule and the reasoning.
    private var homeCollections: (leading: [MediaCollection], trailing: [MediaCollection]) {
        guard settings.layout.collectionsOnHomeEnabled else { return ([], []) }
        return collections.homePlacement
    }

    private var pinnedCollections: [MediaCollection] { homeCollections.leading }
    private var trailingCollections: [MediaCollection] { homeCollections.trailing }

    /// One rail, of either kind.
    private enum DisplayRow: Identifiable {
        case catalog(CatalogRowState)
        case collection(MediaCollection)

        var id: String {
            switch self {
            case .catalog(let row): return row.id
            case .collection(let collection): return collection.homeRowKey
            }
        }
    }

    /// Catalogues and unpinned collections in the single order the viewer arranged, which is how
    /// upstream builds its home rows — a collection is an equal in that list, not something
    /// appended after it.
    private var displayRows: [DisplayRow] {
        let unpinned = trailingCollections
        guard !unpinned.isEmpty else { return model.rows.map(DisplayRow.catalog) }

        let rowsByKey = Dictionary(model.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let collectionsById = Dictionary(unpinned.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        return addons.orderedHomeRows(collectionIds: unpinned.map(\.id)).compactMap { key in
            switch key {
            case .catalog(let catalogKey): return rowsByKey[catalogKey].map(DisplayRow.catalog)
            case .collection(let id): return collectionsById[id].map(DisplayRow.collection)
            }
        }
    }

    var body: some View {
        ScrollViewReader { scroller in
            rails
                .id(Self.topAnchor)
                .onExitCommand(perform: backAction(using: scroller))
        }
        // Returning to Home covers a release passed while it was not on screen.
        .onAppear { releaseTick += 1 }
        .task(id: library.nextContinueWatchingRelease()) { await waitForNextRelease() }
    }

    /// Upstream's `observeContinueWatchingReleases` (1.2.0-beta.1): runs the rail again just
    /// after the next episode airs. The wait is taken in steps of at most 15 minutes, because a
    /// sleeping device stops the clock a single long sleep is counting on.
    private func waitForNextRelease() async {
        while let release = library.nextContinueWatchingRelease() {
            let wait = release.timeIntervalSinceNow + 1
            guard (try? await Task.sleep(for: .seconds(min(max(wait, 0), 15 * 60)))) != nil else { return }
            if Date() >= release { releaseTick += 1 }
        }
    }

    private static let topAnchor = "home.rails.top"

    /// Upstream's "On Select": the source list by default, the details page when the viewer
    /// chose it — for every card, or only for an episode that has not aired.
    private func openContinueWatching(_ entry: ContinueWatchingEntry) {
        switch library.selectionTarget(for: entry, action: settings.layout.continueWatchingClickAction) {
        case .details(let preview): router.openDetail(preview, entryEpisodeVideoId: entry.progress.season == nil ? nil : entry.progress.videoId)
        case .streams(let request):
            library.cache(entry.preview)
            router.openStreams(request)
        }
    }

    private var rails: some View {
        LazyVStack(alignment: .leading, spacing: NuvioTheme.spacing.rail.rowGap) {
            if !continueWatching.isEmpty {
                ContinueWatchingRow(
                    entries: continueWatching,
                    style: settings.layout.continueWatchingCardStyle,
                    onFocusItem: { model.focusedItem = $0 },
                    onSelect: { entry in
                        openContinueWatching(entry)
                    },
                    cardFocus: $focusedCardKey,
                    focusScope: Self.continueScope
                )
                // Continue Watching is gated separately from the catalog rows below it: it is
                // the one rail a viewer sees on every launch, so it is also the one whose extra
                // requests to a rate-limited service are hardest to justify.
                .customPosterScreen(.continueWatching, settings: settings)
            }

            if !upcomingContinueWatching.isEmpty {
                ContinueWatchingRow(
                    title: L10n.text("library.upcoming", fallback: "Upcoming"),
                    entries: upcomingContinueWatching,
                    style: settings.layout.continueWatchingCardStyle,
                    onFocusItem: { model.focusedItem = $0 },
                    onSelect: { entry in
                        openContinueWatching(entry)
                    },
                    cardFocus: $focusedCardKey,
                    focusScope: Self.upcomingScope
                )
                .customPosterScreen(.continueWatching, settings: settings)
            }

            ForEach(pinnedCollections) { collection in
                CollectionRail(
                    collection: collection,
                    focusBinding: $focusedCardKey,
                    onFocusItem: { model.focusedItem = $0 },
                    focusScope: collection.homeRowKey
                )
                .customPosterScreen(.collections, settings: settings)
            }

            ForEach(displayRows) { entry in
                switch entry {
                case .catalog(let row):
                    if !row.items.isEmpty || row.isLoading {
                        CatalogRowView(
                            title: row.title,
                            subtitle: row.subtitle,
                            items: row.items,
                            isLoading: row.isLoading || row.isLoadingMore,
                            backdropExpandEnabled: allowsBackdropExpand,
                            onFocusItem: { model.focusedItem = $0 },
                            onSelect: { router.openDetail($0) },
                            onSeeAll: { router.push(.catalogSeeAll(row.request)) },
                            onReachEnd: {
                                Task { await model.loadMore(row) }
                            },
                            cardFocus: $focusedCardKey,
                            focusScope: row.id
                        )
                    }
                case .collection(let collection):
                    CollectionRail(
                        collection: collection,
                        focusBinding: $focusedCardKey,
                        onFocusItem: { model.focusedItem = $0 },
                        focusScope: collection.homeRowKey
                    )
                }
            }

            ForEach(mediaServers.homeShelves) { shelf in
                CatalogRowView(
                    title: shelf.title,
                    subtitle: shelf.subtitle,
                    items: shelf.items,
                    showsSeeAll: false,
                    backdropExpandEnabled: allowsBackdropExpand,
                    onFocusItem: { model.focusedItem = $0 },
                    onSelect: { router.openDetail($0) },
                    cardFocus: $focusedCardKey,
                    focusScope: "mediaserver:\(shelf.id)"
                )
            }
        }
        // The catalog rails. The two above override this for their own screens; an environment
        // value set closer to the leaf wins, so the order of these two modifiers is not a race.
        .customPosterScreen(.home, settings: settings)
        .environment(\.railFocusGeneration, railFocusGeneration)
        // Claim focus for the content the moment there is a card to hold it. Without this the
        // sidebar pill — the only focusable view while the catalogs load — keeps focus and the
        // panel stays bloomed open, which is not how the app starts on Android.
        .onChange(of: firstCardKey, initial: true) { _, key in
            guard !didClaimInitialFocus, let key else { return }
            didClaimInitialFocus = true
            Task { @MainActor in
                // The card is not registered with the focus engine on the first runloop pass, so
                // a single assignment is silently dropped and the engine parks focus on the
                // sidebar instead. Retry until it sticks.
                //
                // The check has to happen *after* a sleep, never straight after the write:
                // `@FocusState` read back immediately returns what was just written, whether or
                // not the engine accepted it. The old loop asked "did that work?" one line after
                // asking for it, always got yes, and gave up after a single attempt — so whether
                // the content or the menu held focus at launch came down to whether the catalogue
                // had painted within 250ms.
                for delay in [150, 250, 400, 600, 900, 1400] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    // Non-nil here means something in the content has focus — the card we asked
                    // for, or one the viewer has since moved to. Either way, leave it alone.
                    guard focusedCardKey == nil else { return }
                    focusedCardKey = key
                }
            }
        }
    }
}

// MARK: - Modern layout (port of ModernHomeContent / ModernHomeHero)

struct ModernHomeContent: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AppSettings.self) private var settings
    @Environment(\.shellLeadingInset) private var shellLeadingInset
    let model: HomeViewModel

    private var showsHero: Bool { settings.layout.heroSectionEnabled }
    /// `modern_hero_full_screen_backdrop`: the artwork covers the whole frame and the
    /// gradient reaches further right, instead of being confined to the hero band.
    private var fullScreenBackdrop: Bool { settings.layout.modernHeroFullScreenBackdrop }

    /// The height the rails scroll inside. The hero takes the rest and **does not scroll**.
    ///
    /// That is the whole point of the Modern layout: the details at the top describe the card you
    /// are on, so they cannot slide away the moment you touch a rail. Ours had the hero and the
    /// rails in one scroll view, so focusing the first poster pushed the hero half off the top.
    ///
    /// Android hard-codes this at 0.52 of the screen (0.49 with landscape posters). That works
    /// there because its poster size is fixed; here it is a setting — Layout → Poster cards lets
    /// a viewer ask for 330dp-tall posters — so a fixed fraction would clip the row labels for
    /// anyone who changed it, which is exactly what 0.52 did at the default size. Derived from
    /// the row's own parts instead, and clamped so the hero cannot be squeezed out.
    private func rowsViewportHeight(in total: CGFloat) -> CGFloat {
        let metrics = settings.posterMetrics
        let rowTitle = dp(26) + NuvioTheme.components.row.titleBottomSpacing
        // Reserved for the tallest state the *tallest* row can reach, not the one the first row
        // starts in: a card expanded into its backdrop grows a metadata line and two lines of
        // synopsis under it, and sizing for the collapsed label alone cut the synopsis off at
        // the screen edge.
        //
        // Deliberately not conditional on `showsLabels`. It used to be, and turning poster
        // labels off then shrank this viewport by 152 points while the row at the top of it —
        // Continue Watching, whose cards carry their own title and progress line, and which that
        // setting does not govern — stayed exactly as tall. The first row then filled the
        // viewport, the `LazyVStack` below had no room to realise the next one, and because
        // nothing was realised there was nothing for focus to move to: every catalog rail
        // vanished and could not be scrolled back. Reported as "turning off show labels breaks
        // catalogs — I can only see my watchlist".
        let labels: CGFloat = metrics.backdropExpandEnabled ? dp(76) : dp(52)
        let oneRow = rowTitle + NuvioTheme.components.row.verticalPadding * 2 + metrics.height + labels
        return min(max(oneRow, total * 0.42), total * 0.62)
    }

    var body: some View {
        GeometryReader { proxy in
            let rowsHeight = showsHero ? rowsViewportHeight(in: proxy.size.height) : proxy.size.height

            ZStack(alignment: .topLeading) {
                if showsHero {
                    // Back under the menu column and out through the safe margin. The rest of
                    // the stack does not move: see `bleedingLeading`.
                    heroBackdrop(
                        size: proxy.size,
                        bleed: shellLeadingInset + proxy.safeAreaInsets.leading
                    )
                }

                VStack(alignment: .leading, spacing: 0) {
                    if showsHero {
                        ModernHeroInfo(item: model.heroItem)
                            .frame(
                                height: proxy.size.height - rowsHeight,
                                alignment: .bottomLeading
                            )
                            .padding(.horizontal, NuvioTheme.layout.tvSafeHorizontal)
                    }

                    ScrollView(.vertical, showsIndicators: false) {
                        // The viewport clips, as Android's does: rows scrolled past the top
                        // would otherwise paint over the hero they are meant to describe.
                        HomeRailList(model: model)
                            .padding(.bottom, NuvioTheme.spacing.rail.tailPadding)
                    }
                    .frame(height: rowsHeight)
                }
            }
        }
        .ignoresSafeArea()
    }

    /// `bleed` is how much of the screen the shell's menu column and the television's own safe
    /// margin took off the left. Every frame here is widened by it and the whole layer slid back
    /// over them, so the artwork — and the gradient that keeps the menu legible on top of it —
    /// runs to the physical edge of the panel.
    private func heroBackdrop(size: CGSize, bleed: CGFloat) -> some View {
        let width = size.width + max(0, bleed)
        let height = fullScreenBackdrop ? size.height : size.height * 0.82

        return ZStack(alignment: .topLeading) {
            RemoteImage(url: model.heroItem?.backdropUrl, contentMode: .fill) {
                colors.background
            }
            .frame(width: width, height: height, alignment: .top)
            .clipped()
            .animation(NuvioMotion.slowTween, value: model.heroItem?.rowKey)

            ModernHeroGradient(background: colors.background, fullScreen: fullScreenBackdrop)
                .frame(width: width, height: height)
        }
        .frame(width: width, height: size.height, alignment: .top)
        .bleedingLeading(by: bleed)
    }
}

/// Port of `ModernHeroGradientLayer` — a horizontal fade over the left 45% of the frame
/// plus a bottom strip that grounds the rails.
struct ModernHeroGradient: View {
    let background: Color
    var fullScreen: Bool = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    stops: horizontalStops,
                    startPoint: .leading,
                    endPoint: UnitPoint(x: fullScreen ? 0.65 : 0.45, y: 0.5)
                )

                LinearGradient(
                    stops: verticalStops,
                    startPoint: UnitPoint(x: 0.5, y: fullScreen ? 0.64 : 0.82),
                    endPoint: .bottom
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(false)
    }

    private var horizontalStops: [Gradient.Stop] {
        if fullScreen {
            return [
                .init(color: background, location: 0),
                .init(color: background.opacity(0.90), location: 0.22),
                .init(color: background.opacity(0.80), location: 0.46),
                .init(color: background.opacity(0.42), location: 0.76),
                .init(color: .clear, location: 1)
            ]
        }
        return [
            .init(color: background, location: 0),
            .init(color: background.opacity(0.86), location: 0.22),
            .init(color: background.opacity(0.56), location: 0.46),
            .init(color: background.opacity(0.16), location: 0.76),
            .init(color: .clear, location: 1)
        ]
    }

    private var verticalStops: [Gradient.Stop] {
        if fullScreen {
            return [
                .init(color: .clear, location: 0),
                .init(color: background.opacity(0.35), location: 0.30),
                .init(color: background.opacity(0.75), location: 0.60),
                .init(color: background, location: 1)
            ]
        }
        return [
            .init(color: .clear, location: 0),
            .init(color: background.opacity(0.25), location: 0.40),
            .init(color: background.opacity(0.65), location: 0.75),
            .init(color: background, location: 1)
        ]
    }
}

/// Port of the hero text column: logo (or title), metadata row, description.
struct ModernHeroInfo: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AppSettings.self) private var settings
    let item: MetaPreview?
    @State private var logoFailed = false
    @State private var mdbListRatings: MDBListRatings?

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.md) {
            Spacer(minLength: 0)

            if let item {
                titleBlock(item)

                let badges = HeroMetaBadges.texts(ageRating: item.ageRating, status: item.status)
                if !metaTokens(item).isEmpty || !badges.isEmpty || showsHeroRatings {
                    HStack(spacing: NuvioTheme.spacing.md) {
                        ForEach(Array(metaTokens(item).enumerated()), id: \.offset) { index, token in
                            if index > 0 {
                                Circle()
                                    .fill(colors.textSecondary.opacity(0.6))
                                    .frame(width: dp(4), height: dp(4))
                            }
                            Text(token)
                                .nuvioText(NuvioTextStyles.metadata)
                                .foregroundStyle(colors.textSecondary)
                        }
                        if !badges.isEmpty {
                            HeroMetaBadge(texts: badges, color: colors.textSecondary)
                        }
                        if showsHeroRatings, let mdbListRatings {
                            RatingsStrip(ratings: mdbListRatings, maxItems: 3)
                        }
                    }
                }

                if let description = item.description?.nilIfBlank {
                    AutoScrollingText(
                        text: description,
                        lineLimit: 3,
                        isEnabled: settings.layout.heroDescriptionAutoScrollEnabled
                    )
                        .nuvioText(NuvioTextStyles.bodyCompact)
                        .foregroundStyle(colors.textSecondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: dp(520), alignment: .leading)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(NuvioMotion.mediumTween, value: item?.rowKey)
        .task(id: heroRatingsRequest) { await loadHeroRatings() }
    }

    // MARK: MDBList ratings (`mdblist_show_on_hero`)

    /// Upstream's `hasMdbListRatings`: the setting is on and the title has any score. They then
    /// replace the IMDb entry, and the strip shows the first three enabled sources in the
    /// viewer's order. The Modern hero draws them only while ratings are visible on Home; the
    /// Classic hero always does (`ModernHomeHero.kt`, `HeroCarousel.kt`).
    private var hasHeroRatings: Bool {
        settings.mdblist.showOnHero && mdbListRatings.map { !$0.isEmpty } == true
    }

    private var showsHeroRatings: Bool {
        hasHeroRatings && (settings.layout.selectedLayout != .modern
            || settings.layout.homeRatingsVisibility.showsRatings)
    }

    private var heroRatingsRequest: String {
        "\(item?.id ?? "")|\(settings.mdblist.showOnHero)|\(settings.mdblist.enabled)"
    }

    /// Fetched for the title on the hero, where upstream enriches every hero candidate; the
    /// client caches by title, so returning to one costs nothing.
    private func loadHeroRatings() async {
        mdbListRatings = nil
        guard let item, settings.mdblist.showOnHero else { return }
        let ratings = await MDBListClient.ratingsForViewer(
            imdbId: item.imdbId, id: item.id, type: item.type, settings: settings
        )
        guard !Task.isCancelled else { return }
        mdbListRatings = ratings
    }

    @ViewBuilder
    private func titleBlock(_ item: MetaPreview) -> some View {
        if let logo = item.logo?.nilIfBlank, !logoFailed {
            RemoteImage(url: logo, contentMode: .fit, onFailure: { logoFailed = true }) {
                Color.clear
            }
            .frame(height: dp(100), alignment: .leading)
            .frame(minWidth: dp(100), maxWidth: dp(220), alignment: .leading)
        } else {
            Text(item.name)
                .nuvioText(NuvioTextStyles.display)
                .foregroundStyle(colors.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: dp(760), alignment: .leading)
        }
    }

    private func metaTokens(_ item: MetaPreview) -> [String] {
        var tokens: [String] = []
        if let info = item.releaseInfo?.nilIfBlank { tokens.append(info) }
        if settings.layout.homeRatingsVisibility.showsRatings, !hasHeroRatings, let rating = item.imdbRating {
            tokens.append(String(format: "★ %.1f", rating))
        }
        if let runtime = item.runtime?.nilIfBlank { tokens.append(runtime) }
        if !item.genres.isEmpty { tokens.append(item.genres.prefix(3).joined(separator: ", ")) }
        return tokens
    }
}

// MARK: - Classic layout (port of ClassicHomeContent / ClassicFocusGradientBackdrop)

struct ClassicHomeContent: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AppSettings.self) private var settings
    @Environment(\.shellLeadingInset) private var shellLeadingInset
    let model: HomeViewModel

    private var showsHero: Bool { settings.layout.heroSectionEnabled }
    /// `classic_focus_gradient_enabled`: without it Classic drops the backdrop wash entirely
    /// and sits the rails on the flat background.
    private var showsFocusGradient: Bool { settings.layout.classicFocusGradientEnabled }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if showsFocusGradient {
                    // Classic keeps the backdrop as a soft, heavily scrimmed wash behind the
                    // rails — reaching the same edge Modern's does.
                    let bleed = shellLeadingInset + proxy.safeAreaInsets.leading
                    RemoteImage(url: model.heroItem?.backdropUrl, contentMode: .fill) {
                        colors.background
                    }
                    .frame(width: proxy.size.width + max(0, bleed), height: proxy.size.height * 0.75)
                    .clipped()
                    .overlay {
                        LinearGradient(
                            stops: [
                                .init(color: colors.background.opacity(0.55), location: 0),
                                .init(color: colors.background.opacity(0.88), location: 0.55),
                                .init(color: colors.background, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .animation(NuvioMotion.slowTween, value: model.heroItem?.rowKey)
                    .bleedingLeading(by: bleed)
                }

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: NuvioTheme.spacing.xl) {
                        if showsHero {
                            ModernHeroInfo(item: model.heroItem)
                                .frame(height: proxy.size.height * 0.42, alignment: .bottomLeading)
                                .padding(.horizontal, NuvioTheme.layout.tvSafeHorizontal)
                                .padding(.top, NuvioTheme.layout.tvSafeVertical)
                        }

                        HomeRailList(model: model)
                            .padding(.top, showsHero ? 0 : NuvioTheme.layout.tvSafeVertical)
                            .padding(.bottom, NuvioTheme.spacing.rail.tailPadding)
                    }
                }
                .scrollClipDisabled()
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Grid layout (port of GridHomeContent)

struct GridHomeContent: View {
    @Environment(\.nuvioColors) private var colors
    let model: HomeViewModel

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.rail.rowGap) {
                Text(L10n.text("navigation.home"))
                    .nuvioText(NuvioTextStyles.display)
                    .foregroundStyle(colors.textPrimary)
                    .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
                    .padding(.top, NuvioTheme.layout.tvSafeVertical)

                // Grid view drops the hero entirely and disables the focus-expand animation
                // so the denser rail stack stays visually stable.
                HomeRailList(model: model, allowsBackdropExpand: false)
                    .padding(.bottom, NuvioTheme.spacing.rail.tailPadding)
            }
        }
        .scrollClipDisabled()
        .background(colors.background)
    }
}

/// Upstream's `HeroMetaBadges` (1.2.0-beta.5, d0925c79): the age rating and the release status
/// as one outlined badge, split by a hairline when both are known, in the hero's meta row.
enum HeroMetaBadges {
    static func texts(ageRating: String?, status: String?) -> [String] {
        [ageRating?.trimmingCharacters(in: .whitespaces).nilIfBlank, statusText(status)].compactMap { $0 }
    }

    /// TMDB and addon statuses, localised and upper-cased; an unknown one is shown as given.
    static func statusText(_ status: String?) -> String? {
        guard let raw = status?.trimmingCharacters(in: .whitespaces).nilIfBlank else { return nil }
        let text: String = switch raw.lowercased() {
        case "ended": L10n.text("hero.status.ended", fallback: raw)
        case "continuing", "returning series": L10n.text("hero.status.continuing", fallback: raw)
        case "current": L10n.text("hero.status.current", fallback: raw)
        case "cancelled", "canceled": L10n.text("hero.status.cancelled", fallback: raw)
        case "released": L10n.text("hero.status.released", fallback: raw)
        case "planned": L10n.text("hero.status.planned", fallback: raw)
        case "rumored": L10n.text("hero.status.rumored", fallback: raw)
        case "in production": L10n.text("hero.status.in_production", fallback: raw)
        case "post production": L10n.text("hero.status.post_production", fallback: raw)
        default: raw
        }
        return text.uppercased()
    }
}

struct HeroMetaBadge: View {
    let texts: [String]
    let color: Color

    var body: some View {
        HStack(spacing: NuvioTheme.spacing.sm) {
            ForEach(Array(texts.enumerated()), id: \.offset) { index, text in
                if index > 0 {
                    Rectangle()
                        .fill(color.opacity(0.55))
                        .frame(width: 1, height: dp(16))
                }
                Text(text)
                    .nuvioText(NuvioTextStyles.metadata)
                    .fontWeight(.semibold)
                    .foregroundStyle(color)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, NuvioTheme.spacing.sm)
        .padding(.vertical, NuvioTheme.spacing.xs)
        .overlay(RoundedRectangle(cornerRadius: dp(6)).stroke(color.opacity(0.55), lineWidth: 1))
    }
}
