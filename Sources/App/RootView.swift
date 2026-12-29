import SwiftUI

struct RootView: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(Router.self) private var router
    @Environment(AddonStore.self) private var addons
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryBadgeStore.self) private var libraryBadges
    @Environment(CollectionStore.self) private var collections
    @Environment(PluginStore.self) private var plugins
    @Environment(ProfileStore.self) private var profiles
    @Environment(NuvioAccountStore.self) private var account
    @Environment(NuvioSyncService.self) private var sync
    @Environment(SimklAccountStore.self) private var simklAccount
    @Environment(MediaServerStore.self) private var mediaServers
    @Environment(SimklRewatchConsent.self) private var rewatchConsent
    @Environment(SelectHoldReporter.self) private var selectHolds
    @Environment(PartyStore.self) private var party
    @Environment(\.scenePhase) private var scenePhase

    /// Latched once at appearance rather than recomputed: the walk-through must not vanish
    /// under the viewer the moment they install their first add-on in step three.
    @State private var showsFirstRun: Bool?
    /// Latched the first time the shell settles, so the splash is a launch event rather than
    /// something that can return when a later refresh happens to empty the rails.
    @State private var startupComplete = false
    /// Launch update notification, gated by `UpdateBannerPolicy` and never shown during playback.
    @State private var availableUpdate: AppUpdateCheck.Available?

    /// Where this launch is heading, as the splash rule reads it.
    private var splashDestination: StartupSplashPolicy.Destination {
        if showsFirstRun == true { return .setup }
        if showsFirstRun == nil { return .loading }
        return router.path.isEmpty ? .home : .content
    }

    var body: some View {
        @Bindable var router = router

        NavigationStack(path: $router.path) {
            SidebarScaffold {
                tabContent
            }
            .navigationDestination(for: Route.self) { route in
                destination(for: route)
            }
        }
        .alert(
            L10n.text("settings.about.update_available", fallback: "Update available"),
            isPresented: Binding(
                get: {
                    availableUpdate != nil
                        && router.playback == nil
                        && showsFirstRun == false
                        && rewatchConsent.question == nil
                },
                set: { if !$0 { availableUpdate = nil } }
            ),
            presenting: availableUpdate
        ) { update in
            Button(L10n.text("settings.about.update_view_details", fallback: "View details")) {
                availableUpdate = nil
                router.push(.about)
            }
            Button(L10n.text("settings.about.update_ignore", fallback: "Ignore this version")) {
                settings.app.ignoredUpdateVersion = update.version
                availableUpdate = nil
            }
            Button(L10n.text("rewatch_prompt.cancel", fallback: "Not now"), role: .cancel) {
                availableUpdate = nil
            }
        } message: { update in
            Text(
                L10n.format(
                    "settings.about.update_banner_message",
                    fallback: "Version %@ (%@) is available. Open About to view release notes and sideload it.",
                    update.version,
                    update.isPrerelease
                        ? UpdateChannel.beta.displayName
                        : UpdateChannel.stable.displayName
                )
            )
        }

        .background(colors.background)
        .overlay {
            if StartupSplashPolicy.showsSplash(
                enabled: settings.app.startupSplashEnabled,
                isComplete: startupComplete,
                destination: splashDestination
            ) {
                StartupSplashView()
                    .transition(.opacity)
            }
        }
        .task {
            // Ends on the first frame the shell has something to show, or after a bound — a
            // splash that waits on a dead network is a logo the viewer cannot get past.
            try? await Task.sleep(for: .milliseconds(650))
            withAnimation(NuvioMotion.mediumTween) { startupComplete = true }
        }
        .fullScreenCover(isPresented: Binding(
            get: { showsFirstRun == true },
            set: { if !$0 { showsFirstRun = false } }
        )) {
            FirstRunView { showsFirstRun = false }
        }
        .onAppear {
            guard showsFirstRun == nil else { return }
            showsFirstRun = FirstRunView.shouldPresent(settings: settings, addons: addons)
        }
        // Presented here rather than per-rail: the same gesture has to reach the same dialog
        // from Home, Discover, Search, Library and every collection folder.
        .fullScreenCover(item: $router.posterOptions) { request in
            PosterOptionsDialog(request: request) { router.posterOptions = nil }
        }
        .environment(\.posterMetrics, settings.posterMetrics)
        .environment(\.cardDepth, settings.cardDepthStyle)
        .environment(\.navigationFeel, settings.navigationFeel)
        .fullScreenCover(item: $router.playback) { request in
            PlayerView(request: request)
                // Replacing a source remains in the same full-screen presentation, but the
                // decoder must be rebuilt for the new URL rather than retaining the old engine.
                .id(request.id)
                // A second gate, for a reason that is structural rather than incidental: the
                // recognizer lives on its hosting controller's view, and a `fullScreenCover` is
                // *presented* — the root's controller stops receiving presses for as long as the
                // player is up. So the gesture that works everywhere else reached nothing inside
                // the player. One reporter, two recognizers, only one of them in a live
                // hierarchy at a time.
                .selectHoldGate(reporting: selectHolds)
                // What Menu means during playback is decided in one place — `PlayerExitPolicy`,
                // which closes a panel before it hides the transport and hides the transport
                // before it ends playback. The presentation must not have an opinion of its
                // own: any press that slips past the player's own handling and reaches the
                // presentation controller would tear playback down mid-panel, which is the
                // failure this guards. Playback still ends the moment the player calls
                // `dismiss()` — that is not interactive dismissal.
                .interactiveDismissDisabled()
        }
        .task {
            #if DEBUG
            // Opens playback directly, so the UI tests can exercise the transport's focus
            // behaviour without an account, an addon or a stream picker in the way. Inert
            // unless the launch argument is passed.
            if let harness = PlayerHarness.request() { router.playback = harness }
            // Puts a poster in the library grid and a row in Continue Watching, so a test has
            // something to hold Select on. Also inert without its own launch argument.
            LibraryHarness.seed(into: library)
            #endif
            // "Add Profile" and the long-press gesture leave the chooser asking for the
            // Profiles settings rather than Home.
            if profiles.consumeProfileManagementRequest() {
                router.select(.settings)
            }
            // Asked once here rather than by each party surface, which was a standstill: the
            // player's party control was gated on an availability only the panel behind that
            // control ever refreshed, so a cold launch never offered it. Upstream asks on every
            // `ON_START` for the same reason.
            await party.refreshAvailability(isSignedIn: account.isSignedIn)
            await addons.refreshAll()
            // Startup sync, the equivalent of Android's StartupSyncService. Runs after the addon
            // refresh so a pulled addon list lands on top of resolved manifests.
            syncAccount()
            await checkLaunchUpdateIfNeeded()
        }
        // The Trakt or MDBList set the poster badge reads, when that is the library source.
        .task(id: "\(settings.effectiveLibrarySourceMode.rawValue)|\(settings.layout.showLibraryBadge)|\(router.selectedTab.rawValue)") {
            await libraryBadges.refreshIfNeeded(settings: settings)
        }
        // `hide_calendar` while the Calendar is open: back to Home, as upstream navigates away.
        .onChange(of: settings.layout.hideCalendar) { _, hidden in
            if hidden, router.selectedTab == .calendar { router.select(.home) }
        }
        // Library statuses follow watch activity (`LibraryStatusAutomation`), after the same
        // 1.5 s upstream waits for a burst of writes to settle.
        .task(id: library.activityRevision) {
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            library.applyAutomaticStatuses(threshold: settings.watchedThreshold)
        }
        // Playback closing is the moment watch progress is worth pushing.
        .onChange(of: router.playback == nil) { _, closed in
            if closed { syncAccount() }
        }
        // Signing in is the other one. Waiting for the next launch to pull a library the viewer
        // has just proved they own makes the sign-in look as though it did nothing.
        .onChange(of: account.isSignedIn) { _, signedIn in
            if signedIn { syncAccount() }
            Task { await party.refreshAvailability(isSignedIn: signedIn) }
        }
        // And coming back to the app: a television is left running for days, so "at launch"
        // can mean "a week ago". What was watched on a phone this afternoon should be here.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                syncAccount()
                Task { await simklAccount.refresh(tracking: settings.tracking) }
            }
        }
        // The addon store owns catalog ordering but the preference lives in Layout settings.
        .onChange(of: settings.layout.followAddonsOrder, initial: true) { _, follows in
            addons.followsAddonOrder = follows
        }
        // Upstream's rewatch question (`RewatchPromptOverlay`), hosted once for the whole app so
        // it can never appear twice. Yes comes first and takes the focus, as theirs does; Menu
        // dismisses it for the playback that raised it.
        .alert(
            L10n.text("rewatch_prompt.title", fallback: "You already finished this title."),
            isPresented: Binding(
                get: { rewatchConsent.question != nil },
                set: { if !$0, rewatchConsent.question != nil { rewatchConsent.dismiss() } }
            ),
            presenting: rewatchConsent.question
        ) { _ in
            Button(L10n.text("rewatch_prompt.confirm", fallback: "Yes")) { rewatchConsent.grant() }
            Button(L10n.text("rewatch_prompt.dismiss", fallback: "No")) { rewatchConsent.decline() }
            Button(L10n.text("rewatch_prompt.cancel", fallback: "Not now"), role: .cancel) { rewatchConsent.dismiss() }
        } message: { question in
            Text(L10n.format("rewatch_prompt.subtitle_titled", fallback: "%@ — start a rewatch session on Simkl?", question.title))
        }
        .onChange(of: rewatchConsent.question) { _, question in
            if question != nil { rewatchConsent.markShown() }
        }
        .modifier(RootSyncObservers(
            mediaServersVersion: mediaServers.localChangeVersion,
            watchProgressSource: settings.tracking.watchProgressSource,
            librarySourceMode: settings.tracking.librarySourceMode,
            syncAccount: syncAccount,
            onOpenURL: { url in
                guard let deepLink = DeepLink.parse(url) else { return }
                router.open(deepLink)
            }
        ))
    }

    private func checkLaunchUpdateIfNeeded() async {
        guard !LaunchArguments.isUITesting,
              showsFirstRun != true,
              settings.app.updateBannerEnabled
        else { return }
        let channel = settings.app.updateChannel
        guard let candidate = await AppUpdateCheck.fetch(
            channel: channel,
            current: AppUpdateCheck.currentVersion
        ) else { return }
        guard UpdateBannerPolicy.shouldShow(
            isRemoteNewer: true,
            force: false,
            bannerEnabled: settings.app.updateBannerEnabled,
            dismissedTag: settings.app.ignoredUpdateVersion,
            updateTag: candidate.version
        ) else { return }
        availableUpdate = candidate
    }

    private func syncAccount() {
        guard account.isSignedIn else { return }
        sync.sync(
            account: account,
            library: library,
            collections: collections,
            addons: addons,
            plugins: plugins,
            profiles: profiles,
            settings: settings,
            mediaServers: mediaServers
        )
    }

    @ViewBuilder
    private var tabContent: some View {
        switch router.selectedTab {
        case .home: HomeView()
        case .discover: DiscoverView()
        case .search: SearchView()
        case .library: LibraryView()
        case .calendar: CalendarView()
        case .settings: SettingsView()
        }
    }

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        switch route {
        case .detail(let request):
            MetaDetailsView(request: request)
        case .streams(let request):
            StreamsView(request: request)
        case .catalogSeeAll(let request):
            CatalogSeeAllView(request: request)
        case .castMember(let request):
            CastDetailView(request: request)
        case .tmdbBrowse(let request):
            TMDBBrowseView(request: request)
        case .collectionFolder(let request):
            CollectionFolderView(request: request)
        case .comments(let request):
            CommentsView(
                imdbId: request.imdbId,
                contentType: request.contentType,
                title: request.title
            )
        case .qrSignIn:
            AuthQrSignInView()
        case .addonManager:
            AddonManagerView()
        case .pluginManager:
            PluginManagerView()
        case .collectionManager:
            CollectionManagerView()
        case .streamFormat:
            StreamFormatEditorView()
        case .streamBadgeRules:
            StreamBadgeRulesView()
        case .repositoryConfig:
            RepositoryConfigView()
        case .customPoster:
            CustomPosterView()
        case .customTheme:
            CustomThemeView()
        case .subtitleAppearance:
            SubtitleAppearanceEditorView()
        case .catalogOrder:
            CatalogOrderView()
        case .themeSettings:
            ThemeSettingsView()
        case .layoutSettings:
            LayoutSettingsView()
        case .playbackSettings:
            PlaybackSettingsView()
        case .watchParty:
            PartyView()
        case .about:
            AboutView()
        }
    }
}

/// Shared page chrome for the pushed screens — full-bleed background plus the TV-safe inset
/// the Compose screens get from `NuvioLayout.tvSafe*`.
struct NuvioScreenBackground<Content: View>: View {
    @Environment(\.nuvioColors) private var colors
    var horizontalPadding: CGFloat = NuvioTheme.layout.tvSafeHorizontal
    var verticalPadding: CGFloat = NuvioTheme.layout.tvSafeVertical
    @ViewBuilder var content: Content

    var body: some View {
        ZStack {
            colors.background.ignoresSafeArea()
            content
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // `horizontalPadding` *is* the overscan allowance — it is `tvSafeHorizontal`. Laying it
        // out inside the platform's own 80pt margin charged for the same thing twice and put a
        // pushed screen's content 176pt into a 1920pt one. `SidebarScaffold` takes the same
        // ownership for the screens that live inside it; this keeps a pushed screen in step with
        // them. Vertical is left alone.
        .ignoresSafeArea(edges: .horizontal)
    }
}

/// The branded launch screen, gated by `StartupSplashPolicy`.
///
/// Deliberately plain: it stands in front of the app for well under a second, and anything that
/// animates in that window reads as a stutter rather than as polish. The accent follows the
/// viewer's theme so the very first frame is already their app rather than a stock one.
struct StartupSplashView: View {
    @Environment(\.nuvioColors) private var colors

    var body: some View {
        ZStack {
            colors.background.ignoresSafeArea()
            VStack(spacing: NuvioTheme.spacing.lg) {
                Image(systemName: "play.square.stack.fill")
                    .font(.system(size: dp(88), weight: .semibold))
                    .foregroundStyle(colors.secondary)
                Text("Nuvio")
                    .nuvioText(NuvioTextStyles.display)
                    .foregroundStyle(colors.textPrimary)
            }
        }
        .accessibilityIdentifier("startup.splash")
    }
}

/// Extracted from `RootView.body` to keep SwiftUI's modifier-chain type-checking fast.
private struct RootSyncObservers: ViewModifier {
    let mediaServersVersion: Int
    let watchProgressSource: WatchProgressSource
    let librarySourceMode: LibrarySourceMode
    let syncAccount: () -> Void
    let onOpenURL: (URL) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: mediaServersVersion) { _, _ in
                syncAccount()
            }
            // Upstream 1.2.0-beta.11 (834f81e, 9139fb4): switching watch progress or library back
            // to Nuvio Sync pulls remote state right away; `PreferenceStore` stamped
            // `settingsUpdatedAt` on the write so `syncSettings` pushes the new choice.
            .onChange(of: watchProgressSource) { _, source in
                if source == .local { syncAccount() }
            }
            .onChange(of: librarySourceMode) { _, mode in
                if mode == .local { syncAccount() }
            }
            .onOpenURL(perform: onOpenURL)
    }
}
