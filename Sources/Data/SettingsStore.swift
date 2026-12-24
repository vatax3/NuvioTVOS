import SwiftUI
import Observation

/// Where a video counts as watched: upstream's `WatchProgress.COMPLETED_THRESHOLD`. A tracking
/// source with its own threshold can raise it (`AppSettings.watchedThreshold`), never lower it.
enum WatchedThreshold {
    static let standard: Double = 0.90
}

// MARK: - Layout modes (port of HomeLayout / ExperienceMode / ContinueWatchingCardStyle)

enum HomeLayout: String, SettingsOption {
    case classic = "CLASSIC", grid = "GRID", modern = "MODERN"

    var displayName: String {
        switch self {
        case .classic: return "Classic View"
        case .grid: return "Grid View"
        case .modern: return "Modern View"
        }
    }

    var summary: String {
        switch self {
        case .classic: return "Focused backdrop with poster rails underneath."
        case .grid: return "Dense grid of catalogs, no hero."
        case .modern: return "Full-bleed hero carousel with floating rails."
        }
    }
}

enum ExperienceMode: String, SettingsOption {
    case essential = "ESSENTIAL", advanced = "ADVANCED"

    var displayName: String { self == .essential ? "Essential" : "Advanced" }

    var summary: String {
        switch self {
        case .essential: return "A trimmed set of options for a simple, get-out-of-the-way setup."
        case .advanced: return "Every playback, addon and integration control Nuvio exposes."
        }
    }
}

enum ContinueWatchingCardStyle: String, SettingsOption {
    case poster = "POSTER", landscape = "LANDSCAPE"
    var displayName: String { self == .poster ? "Poster" : "Landscape" }
}

// MARK: - Theme & shell settings (port of ThemeDataStore + ExperienceModeDataStore)

@Observable
@MainActor
final class SettingsStore: PreferenceStore {
    init() { super.init(namespace: "app") }

    var theme: AppTheme {
        get { option("selected_theme", default: .crimson) }
        set { setOption("selected_theme", newValue) }
    }

    /// `custom_theme_colors`, as one accent rather than three. Read only when `theme` is
    /// `.custom`; see `CustomThemePalette` for why the other two are derived rather than asked
    /// for, and why the value is typed on a phone.
    var customThemeAccentHex: String {
        get { string("custom_theme_accent", default: CustomThemePalette.defaultHex) }
        set { setString("custom_theme_accent", newValue) }
    }

    var font: AppFont {
        get { option("selected_font", default: .inter) }
        set { setOption("selected_font", newValue) }
    }

    /// `startup_splash_enabled`. Off by default, unlike upstream's: a sideloaded app is opened
    /// by someone who already knows what they installed, and a logo between them and Home is a
    /// delay rather than a welcome. Offered because it is a taste, not because it is a default.
    var startupSplashEnabled: Bool {
        get { bool("startup_splash_enabled", default: false) }
        set { setBool("startup_splash_enabled", newValue) }
    }

    var amoledMode: Bool {
        get { bool("amoled_mode", default: false) }
        set { setBool("amoled_mode", newValue) }
    }

    var amoledSurfaces: Bool {
        get { bool("amoled_surfaces_mode", default: false) }
        set { setBool("amoled_surfaces_mode", newValue) }
    }

    /// `advanced_remember_last_profile`: reopen the profile that was active at shutdown.
    ///
    /// Key and default both live in `RememberLastProfile`, because this store and `ProfileStore`
    /// each had their own and disagreed — the switch read on here while launch behaved as off.
    var remembersLastProfile: Bool {
        get {
            RememberLastProfile.resolve(
                current: storedValue(RememberLastProfile.key),
                legacy: storedValue(RememberLastProfile.legacyKey)
            )
        }
        set { setBool(RememberLastProfile.key, newValue) }
    }

    var settingsUIStyle: SettingsUIStyle {
        get { option("settings_ui_style", default: .rail) }
        set { setOption("settings_ui_style", newValue) }
    }

    /// `app_language`: the interface language, independent of the television's.
    ///
    /// Writing it also swaps the bundle `L10n` resolves against, so the change takes effect
    /// without a relaunch — which matters, because a tvOS app cannot relaunch itself.
    var language: AppLanguage {
        get { AppLanguage.from(string("app_language", default: "")) }
        set {
            setString("app_language", newValue.rawValue)
            L10n.use(newValue)
        }
    }

    var experienceMode: ExperienceMode {
        get { option("experience_mode", default: .advanced) }
        set { setOption("experience_mode", newValue) }
    }

    var experienceModeChosen: Bool {
        get { bool("experience_mode_chosen", default: false) }
        set { setBool("experience_mode_chosen", newValue) }
    }

    /// `update_channel`: device-local release stream for update notifications (`stable` / `beta`).
    /// Defaults to `.beta` when running a prerelease build, otherwise `.stable` — port of
    /// upstream `UpdatePreferences.updateChannel`.
    var updateChannel: UpdateChannel {
        get {
            UpdateChannel.fromStoredValue(storedValue("update_channel") as? String)
                ?? UpdateChannel.defaultForVersion(AppUpdateCheck.currentVersion)
        }
        set { setOption("update_channel", newValue) }
    }

    /// `update_banner_enabled`: whether to announce newer releases automatically on launch.
    var updateBannerEnabled: Bool {
        get { bool("update_banner_enabled", default: true) }
        set { setBool("update_banner_enabled", newValue) }
    }

    /// `ignored_release_tag`: release version the viewer explicitly chose to ignore in the banner.
    var ignoredUpdateVersion: String {
        get { string("ignored_release_tag", default: "") }
        set { setString("ignored_release_tag", newValue) }
    }

    /// Essential mode hides the deep playback/integration surfaces, matching Android.
    var showsAdvancedSettings: Bool { experienceMode == .advanced }

    var colors: NuvioColorScheme {
        NuvioColorScheme(
            palette: ThemeColors.palette(for: theme, accentHex: customThemeAccentHex),
            amoledMode: amoledMode,
            amoledSurfaces: amoledSurfaces
        )
    }
}

// MARK: - Aggregate

/// One handle on every settings store, so views take a single environment object instead of
/// nine, and so cross-cutting reads (e.g. the watched threshold) have one obvious home.
@Observable
@MainActor
final class AppSettings {
    let app = SettingsStore()
    let player = PlayerSettingsStore()
    let layout = LayoutSettingsStore()
    let debrid = DebridSettingsStore()
    let tracking = TrackingSettingsStore()
    let tmdb = TmdbSettingsStore()
    let mdblist = MDBListSettingsStore()
    let skipIntro = SkipIntroSettingsStore()
    let streamBadges = StreamBadgeSettingsStore()
    let trailers = TrailerSettingsStore()
    /// Per-title audio and subtitle memory, under upstream's `track_preference` keys.
    let trackPreference = TrackPreferenceStore()
    /// Per-output-route audio delay memory, device-local like upstream's `AudioDelayRouteDataStore`.
    let audioDelayRoutes = AudioDelayRouteStore()

    /// Fraction of a video that counts as watched — used by Continue Watching and episode ticks.
    /// While Simkl is the progress source, raised to where Simkl counts a watch, so the account and
    /// this device agree on what is finished (upstream's `localCompletionThresholdFor`). The credits
    /// marker is per playback and is left to the player.
    ///
    /// The base is upstream's fixed `COMPLETED_THRESHOLD`, not the next-episode setting: until
    /// 1.0.78 the two were one number here, so moving when the next-episode card appears also
    /// moved when a title counted as watched, and the shared key made each app read the other's
    /// choice for a different purpose. MDBList raises it as Simkl does since 1.2.0-beta.8
    /// (f343c42b3, `localCompletionThresholdFor`).
    var watchedThreshold: Double {
        let sourcePercent: Double?
        switch effectiveWatchProgressSource {
        case .simkl: sourcePercent = Double(tracking.simklWatchedThresholdPercent)
        case .mdblist: sourcePercent = Double(tracking.mdbListWatchedThresholdPercent)
        default: sourcePercent = nil
        }
        return SimklCompletion.localThreshold(base: WatchedThreshold.standard, simklPercent: sourcePercent)
    }

    // MARK: Tracking sources

    /// The tracking accounts actually signed in, which is what decides whether a source
    /// preference can be honoured.
    var connectedTrackingProviders: Set<TrackingProviderId> {
        var out: Set<TrackingProviderId> = []
        if tracking.isTraktAuthenticated { out.insert(.trakt) }
        if tracking.isSimklAuthenticated { out.insert(.simkl) }
        if tracking.isMDBListAuthenticated { out.insert(.mdblist) }
        return out
    }

    /// Always read these rather than the raw preference: a preference pointing at a provider the
    /// viewer is not signed into falls back to this device instead of showing nothing.
    var effectiveWatchProgressSource: WatchProgressSource {
        TrackingSources.effectiveWatchProgressSource(
            tracking.watchProgressSource, connected: connectedTrackingProviders
        )
    }

    var effectiveLibrarySourceMode: LibrarySourceMode {
        TrackingSources.effectiveLibrarySourceMode(
            tracking.librarySourceMode, connected: connectedTrackingProviders
        )
    }

    var effectiveRatingSource: TrackingProviderId? {
        TrackingSources.effectiveRatingSource(
            tracking.ratingSource, connected: connectedTrackingProviders
        )
    }

    /// Resolved poster geometry, injected into the environment so every rail and grid picks up
    /// the viewer's Layout settings instead of the static tokens.
    var posterMetrics: PosterMetrics {
        PosterMetrics(
            width: dp(CGFloat(layout.posterCardWidthDp)),
            height: dp(CGFloat(layout.posterCardHeightDp)),
            cornerRadius: dp(CGFloat(layout.posterCardCornerRadiusDp)),
            showsLabels: layout.labelsEnabledForSelectedLayout,
            preferLandscape: layout.modernLandscapePostersEnabled,
            backdropExpandEnabled: layout.focusedPosterBackdropExpandEnabled,
            backdropExpandDelay: layout.focusedPosterBackdropExpandDelaySeconds,
            showsFullReleaseDate: layout.showFullReleaseDate,
            showsRatings: layout.homeRatingsVisibility.showsRatings,
            showsLandscapeLogo: layout.alwaysShowLandscapeClearlogo
        )
    }

    /// The four Next Up preferences in one value, so every caller of `continueWatching` reads
    /// the same set rather than each assembling its own.
    var nextUpOptions: NextUpOptions {
        NextUpOptions(
            isEnabled: layout.continueWatchingEnabled,
            allowsUnaired: layout.showUnairedNextUp,
            fromFurthestEpisode: layout.nextUpFromFurthestEpisode,
            dismissedKeys: layout.dismissedNextUpKeys
        )
    }

    /// Subtitle appearance, shared by the overlay that draws addon tracks and the style rules
    /// applied to tracks embedded in the stream.
    var subtitleStyle: SubtitleStyle {
        SubtitleStyle(
            sizeScale: player.subtitleSize,
            bold: player.subtitleBold,
            textColor: Color(argbHex: player.subtitleTextColor),
            backgroundColor: Color(argbHex: player.subtitleBackgroundColor),
            outlineEnabled: player.subtitleOutlineEnabled,
            outlineColor: Color(argbHex: player.subtitleOutlineColor),
            outlineWidth: Double(player.subtitleOutlineWidth),
            verticalOffset: player.subtitleVerticalOffset,
            ass: AssSubtitleStyle(
                customize: player.subtitleCustomizeAss,
                sizeScale: player.assSubtitleSize,
                verticalOffset: player.assSubtitleVerticalOffset,
                bold: player.assSubtitleBold,
                textColor: Color(argbHex: player.assSubtitleTextColor),
                backgroundColor: Color(argbHex: player.assSubtitleBackgroundColor),
                outlineEnabled: player.assSubtitleOutlineEnabled,
                outlineColor: Color(argbHex: player.assSubtitleOutlineColor),
                outlineWidth: Double(player.assSubtitleOutlineWidth),
                fontId: player.assSubtitleFontId,
                backgroundRadius: Double(player.assSubtitleBackgroundRadius),
                shadowEnabled: player.assSubtitleShadowEnabled,
                shadowOpacity: Double(player.assSubtitleShadowOpacity),
                shadowSize: Double(player.assSubtitleShadowSize)
            ),
            stripsSDH: player.subtitleStripSDH,
            hdrStyleEnabled: player.subtitleHDRStyleEnabled,
            hdrTextColor: Color(argbHex: player.subtitleHDRTextColor),
            hdrBrightness: player.subtitleHDRBrightness,
            fontId: player.subtitleFontId,
            backgroundRadius: Double(player.subtitleBackgroundRadius),
            shadowEnabled: player.subtitleShadowEnabled,
            shadowOpacity: Double(player.subtitleShadowOpacity),
            shadowSize: Double(player.subtitleShadowSize)
        )
    }

    /// One stored track language with its placeholders resolved, or nil for none.
    ///
    /// `device` is this Apple TV's language. `none` and `forced` are values upstream stores (and
    /// syncs) for "no subtitle language" and "forced tracks only"; neither names a language, so
    /// neither may count as a preference — upstream's `isSubtitleLanguageChoice` (83d26625).
    static func resolvedTrackLanguage(_ stored: String) -> String? {
        let value = stored.trimmingCharacters(in: .whitespaces)
        switch value.lowercased() {
        case "", "none", "forced": return nil
        case "device": return Locale.current.language.languageCode?.identifier
        default: return MediaLanguage.normalise(value)
        }
    }

    /// The preferred and secondary subtitle languages, resolved, for `SubtitleSelector.order`.
    /// Passing the stored values made the default — `device` — match no track at all: the
    /// ranking never applied, and "show only preferred languages" hid every track.
    var subtitleOrderLanguages: (preferred: String, secondary: String) {
        (
            Self.resolvedTrackLanguage(player.subtitlePreferredLanguage) ?? "",
            Self.resolvedTrackLanguage(player.subtitleSecondaryLanguage) ?? ""
        )
    }

    /// Track languages in preference order, with the placeholders resolved. mpv takes the list
    /// and picks the best match; an empty list leaves the choice to the file.
    private func trackLanguages(_ preferred: String, _ fallback: String) -> [String] {
        [preferred, fallback]
            .compactMap(Self.resolvedTrackLanguage)
            .reduce(into: [String]()) { list, code in
                if !list.contains(code) { list.append(code) }
            }
    }

    /// The audio settings the engine is built with. Amplification is only carried in when the
    /// viewer asked for it to be remembered — otherwise every film starts at zero.
    var playerAudioMix: PlayerAudioMix.Options {
        PlayerAudioMix.Options(
            amplificationDb: player.persistAudioAmplification ? player.audioAmplificationDb : 0,
            centerMixLevelDb: player.centerMixLevelDb,
            normalizesDownmix: player.downmixNormalization,
            lfeLevel: player.downmixLfeLevel
        )
    }

    var audioTrackLanguages: [String] {
        trackLanguages(player.preferredAudioLanguage, player.secondaryPreferredAudioLanguage)
    }

    var subtitleTrackLanguages: [String] {
        trackLanguages(player.subtitlePreferredLanguage, player.subtitleSecondaryLanguage)
    }

    var navigationFeel: NavigationFeel {
        NavigationFeel(
            fastHorizontal: layout.fastHorizontalNavigationEnabled,
            smoothBringIntoView: layout.smoothBringIntoViewEnabled
        )
    }

    var catalogPresentation: CatalogPresentation {
        CatalogPresentation(
            showsAddonName: layout.catalogAddonNameEnabled,
            showsTypeSuffix: layout.catalogTypeSuffixEnabled,
            customTitles: layout.customCatalogTitles,
            hidesUnreleased: layout.hideUnreleasedContent,
            showsFullReleaseDate: layout.showFullReleaseDate
        )
    }

    var cardDepthStyle: CardDepthStyle {
        CardDepthStyle(
            enabled: layout.cardDepthEnabled,
            posters: layout.cardDepthPostersEnabled,
            continueWatching: layout.cardDepthContinueWatchingEnabled,
            episodes: layout.cardDepthEpisodeCardsEnabled,
            cast: layout.cardDepthCastEnabled,
            trailers: layout.cardDepthTrailersEnabled,
            edgeStrength: layout.cardDepthEdgeStrength,
            edgeCoverage: layout.cardDepthEdgeCoverage,
            sheenStrength: layout.cardDepthSheenStrength
        )
    }

    // MARK: - Account sync

    /// Namespaced stores, in the order the settings blob carries them.
    private var syncedStores: [(String, PreferenceStore)] {
        [
            ("app", app), ("player", player), ("layout", layout), ("debrid", debrid),
            ("tracking", tracking), ("tmdb", tmdb), ("mdblist", mdblist),
            ("skipIntro", skipIntro), ("streamBadges", streamBadges), ("trailers", trailers),
            ("trackPreference", trackPreference)
        ]
    }

    /// When this device last changed a setting, used to decide which side of the sync wins.
    /// `PreferenceStore` stamps it on every write.
    var settingsUpdatedAt: Date? {
        let value = UserDefaults.standard.double(forKey: PreferenceStore.syncStampKey)
        return value > 0 ? Date(timeIntervalSince1970: value) : nil
    }

    /// The profile settings blob, in the Android app's shape. See `SettingsBlob`.
    func exportSyncedSettings(preserving remote: [String: AnyJSON]? = nil) -> [String: AnyJSONValue] {
        SettingsBlob.export(
            Dictionary(uniqueKeysWithValues: syncedStores.map { ($0.0, $0.1.storedValuesForSync()) }),
            preserving: remote
        )
    }

    func importSyncedSettings(_ payload: [String: AnyJSON]) {
        guard SettingsBlob.isCurrentShape(payload) else {
            // Written by an earlier build of this app. Read it the old way, once: the next push
            // replaces it with the shared shape.
            let legacy = SettingsBlob.legacyChanges(from: payload)
            for (name, store) in syncedStores {
                guard let values = legacy[name] else { continue }
                store.importFromSync(values)
            }
            return
        }
        let local = Dictionary(uniqueKeysWithValues: syncedStores.map { ($0.0, $0.1.storedValuesForSync()) })
        let changes = SettingsBlob.changes(from: payload, local: local)
        for (name, store) in syncedStores {
            guard let change = changes[name] else { continue }
            store.applySyncChange(change)
        }
    }

    var tmdbOptions: TMDBClient.TMDBOptions {
        TMDBClient.TMDBOptions(
            useArtwork: tmdb.useArtwork,
            useBasicInfo: tmdb.useBasicInfo,
            useCredits: tmdb.useCredits,
            useDetails: tmdb.useDetails,
            useTrailers: tmdb.useTrailers,
            useNetworks: tmdb.useNetworks,
            useProductions: tmdb.useProductions,
            useReleaseDates: tmdb.useReleaseDates,
            useMoreLikeThis: tmdb.useMoreLikeThis
        )
    }

    var streamFilterInput: StreamFilterEngine.Input {
        StreamFilterEngine.Input(
            minimumQuality: debrid.streamMinimumQuality,
            dolbyVisionFilter: debrid.streamDolbyVisionFilter,
            hdrFilter: debrid.streamHdrFilter,
            codecFilter: debrid.streamCodecFilter,
            sortMode: debrid.streamSortMode,
            maxResults: debrid.streamMaxResults,
            preferences: debrid.streamPreferences
        )
    }
}
