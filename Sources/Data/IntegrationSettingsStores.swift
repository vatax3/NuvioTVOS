import Foundation
import Observation

// MARK: - Debrid (port of DebridSettingsDataStore)

@Observable
@MainActor
final class DebridSettingsStore: PreferenceStore {
    init() { super.init(namespace: "debrid") }

    override var secureKeys: Set<String> {
        ["real_debrid_api_key", "premiumize_api_key", "torbox_api_key"]
    }

    var enabled: Bool {
        get { bool("debrid_enabled", default: false) }
        set { setBool("debrid_enabled", newValue) }
    }

    var cloudLibraryEnabled: Bool {
        get { bool("cloud_library_enabled", default: true) }
        set { setBool("cloud_library_enabled", newValue) }
    }

    var realDebridApiKey: String {
        get { secureString("real_debrid_api_key", default: "") }
        set { setSecureString("real_debrid_api_key", newValue) }
    }

    var premiumizeApiKey: String {
        get { secureString("premiumize_api_key", default: "") }
        set { setSecureString("premiumize_api_key", newValue) }
    }

    var torboxApiKey: String {
        get { secureString("torbox_api_key", default: "") }
        set { setSecureString("torbox_api_key", newValue) }
    }

    var preferredResolverProviderId: String {
        get { string("preferred_resolver_provider_id", default: "") }
        set { setString("preferred_resolver_provider_id", newValue) }
    }

    var instantPlaybackPreparationLimit: Int {
        get { int("instant_playback_preparation_limit", default: 2) }
        set { setInt("instant_playback_preparation_limit", min(max(newValue, 0), 5)) }
    }

    var streamMaxResults: Int {
        get { int("stream_max_results", default: 0) }
        set { setInt("stream_max_results", newValue <= 0 ? 0 : min(newValue, 100)) }
    }

    var streamSortMode: DebridStreamSortMode {
        get { option("stream_sort_mode", default: .default) }
        set { setOption("stream_sort_mode", newValue) }
    }

    var streamMinimumQuality: DebridStreamMinimumQuality {
        get { option("stream_minimum_quality", default: .any) }
        set { setOption("stream_minimum_quality", newValue) }
    }

    var streamDolbyVisionFilter: DebridStreamFeatureFilter {
        get { option("stream_dolby_vision_filter", default: .any) }
        set { setOption("stream_dolby_vision_filter", newValue) }
    }

    var streamHdrFilter: DebridStreamFeatureFilter {
        get { option("stream_hdr_filter", default: .any) }
        set { setOption("stream_hdr_filter", newValue) }
    }

    var streamCodecFilter: DebridStreamCodecFilter {
        get { option("stream_codec_filter", default: .any) }
        set { setOption("stream_codec_filter", newValue) }
    }

    var streamPreferences: DebridStreamPreferences {
        get { codable("stream_preferences", default: DebridStreamPreferences()) }
        set { setCodable("stream_preferences", newValue) }
    }

    /// `debrid_stream_name_template` / `debrid_stream_description_template`, kept together
    /// because they are edited together. Stored as typed rather than resolved, so a viewer who
    /// clears a field and comes back sees their empty field, not the default text.
    var streamTemplates: DebridStreamTemplates {
        get {
            DebridStreamTemplates(
                name: string("debrid_stream_name_template", default: DebridStreamTemplate.defaultName),
                description: string(
                    "debrid_stream_description_template", default: DebridStreamTemplate.defaultDescription
                )
            )
        }
        set {
            setString("debrid_stream_name_template", newValue.name)
            setString("debrid_stream_description_template", newValue.description)
        }
    }

    /// `debrid_format_server_results`: applies the stream name/description templates above to
    /// Jellyfin, Emby, Plex, and Silo results as well (synced with Android under `debrid_settings`).
    var formatServerResults: Bool {
        get { bool("debrid_format_server_results", default: false) }
        set { setBool("debrid_format_server_results", newValue) }
    }

    // MARK: Derived

    func apiKey(for provider: DebridProvider) -> String {
        switch provider {
        case .realDebrid: return realDebridApiKey
        case .premiumize: return premiumizeApiKey
        case .torbox: return torboxApiKey
        }
    }

    func setApiKey(_ key: String, for provider: DebridProvider) {
        switch provider {
        case .realDebrid: realDebridApiKey = key
        case .premiumize: premiumizeApiKey = key
        case .torbox: torboxApiKey = key
        }
    }

    var configuredCredentials: [DebridCredential] {
        DebridProvider.allCases.compactMap { provider in
            let key = apiKey(for: provider).trimmingCharacters(in: .whitespacesAndNewlines)
            return key.isEmpty ? nil : DebridCredential(provider: provider, apiKey: key)
        }
    }

    /// The provider used to turn a torrent into a playable link.
    var activeResolver: DebridCredential? {
        let configured = configuredCredentials
        if let preferred = DebridProvider(rawValue: preferredResolverProviderId),
           let match = configured.first(where: { $0.provider == preferred }) {
            return match
        }
        return configured.first
    }

    var canResolvePlayableLinks: Bool { enabled && activeResolver != nil }

    var cacheCheckCredentials: [DebridCredential] {
        guard enabled else { return [] }
        return configuredCredentials.filter { $0.provider.supportsCacheCheck }
    }
}

// MARK: - Tracking (port of TraktSettingsDataStore)

@Observable
@MainActor
final class TrackingSettingsStore: PreferenceStore {
    init(defaults: UserDefaults = .standard) {
        super.init(namespace: "tracking", defaults: defaults)
        migrateLocalProgressSource()
    }

    /// `LOCAL` was this app's name for upstream's `NUVIO_SYNC` until 1.0.75.
    private func migrateLocalProgressSource() {
        guard storedValue("watch_progress_source") as? String == "LOCAL" else { return }
        migrating { setOption("watch_progress_source", WatchProgressSource.local) }
    }

    override var secureKeys: Set<String> {
        [
            "trakt_client_secret", "trakt_access_token", "trakt_refresh_token",
            "simkl_access_token", "mdblist_access_token", "mdblist_refresh_token"
        ]
    }

    /// The viewer's request, which `AppSettings.effectiveWatchProgressSource` resolves against the
    /// accounts signed in here. Upstream's default is `TRAKT` for both sources, falling back to
    /// Nuvio while Trakt is not connected; ours was the fallback itself until 1.0.75, so a viewer
    /// who signed into Trakt and never chose read Trakt on Android and Nuvio here.
    var watchProgressSource: WatchProgressSource {
        get {
            // A value pushed by a tvOS build older than 1.0.75, before the init migration runs again.
            if storedValue("watch_progress_source") as? String == "LOCAL" { return .local }
            return option("watch_progress_source", default: .trakt)
        }
        set { setOption("watch_progress_source", newValue) }
    }

    var librarySourceMode: LibrarySourceMode {
        get { option("library_source_mode", default: .trakt) }
        set { setOption("library_source_mode", newValue) }
    }

    /// `rating_source`: which tracking account reads and saves the viewer's own ratings.
    /// Absent when off, matching upstream's `TraktSettingsDataStore.setRatingSource`.
    var ratingSource: TrackingProviderId? {
        get { TrackingProviderId.fromStorage(storedValue("rating_source") as? String) }
        set {
            if let newValue {
                setString("rating_source", newValue.rawValue)
            } else {
                remove("rating_source")
            }
        }
    }

    var ratingSourceOption: RatingSourceOption {
        get { RatingSourceOption(provider: ratingSource) }
        set { ratingSource = newValue.providerId }
    }

    /// `remembered_watch_progress_source` and `remembered_library_source_mode`: the account source
    /// a disconnect replaced, restored when that account connects again.
    var rememberedWatchProgressSource: WatchProgressSource? {
        get { (storedValue("remembered_watch_progress_source") as? String).flatMap(WatchProgressSource.init(rawValue:)) }
        set { if let newValue { setOption("remembered_watch_progress_source", newValue) } else { remove("remembered_watch_progress_source") } }
    }

    var rememberedLibrarySourceMode: LibrarySourceMode? {
        get { (storedValue("remembered_library_source_mode") as? String).flatMap(LibrarySourceMode.init(rawValue:)) }
        set { if let newValue { setOption("remembered_library_source_mode", newValue) } else { remove("remembered_library_source_mode") } }
    }

    /// Upstream's `TrackingSourceController.selectWatchProgressSource`: a choice made by hand
    /// forgets the remembered one.
    func selectWatchProgressSource(_ source: WatchProgressSource) {
        if rememberedWatchProgressSource != nil { rememberedWatchProgressSource = nil }
        if watchProgressSource != source { watchProgressSource = source }
    }

    func selectLibrarySourceMode(_ mode: LibrarySourceMode) {
        if rememberedLibrarySourceMode != nil { rememberedLibrarySourceMode = nil }
        if librarySourceMode != mode { librarySourceMode = mode }
    }

    /// Upstream's `reconcileConnectedProviders`, run as theirs is while the tracking settings are
    /// on screen. A source whose account is not connected is replaced by the fallback and
    /// remembered; a remembered source whose account is connected again is restored, but only
    /// over the fallback, never over a choice made since.
    func reconcileSources(connected: Set<TrackingProviderId>) {
        let storedProgress = watchProgressSource
        let storedLibrary = librarySourceMode
        let rememberedProgress = rememberedWatchProgressSource
        let rememberedLibrary = rememberedLibrarySourceMode

        let requestedProgress = rememberedProgress.flatMap { remembered in
            storedProgress == .local && remembered.providerId.map(connected.contains) == true ? remembered : nil
        } ?? storedProgress
        let requestedLibrary = rememberedLibrary.flatMap { remembered in
            storedLibrary == .local && remembered.providerId.map(connected.contains) == true ? remembered : nil
        } ?? storedLibrary

        let effectiveProgress = TrackingSources.effectiveWatchProgressSource(requestedProgress, connected: connected)
        let effectiveLibrary = TrackingSources.effectiveLibrarySourceMode(requestedLibrary, connected: connected)

        if storedProgress != effectiveProgress {
            if effectiveProgress == rememberedProgress {
                rememberedWatchProgressSource = nil
            } else if storedProgress.providerId != nil {
                rememberedWatchProgressSource = storedProgress
            }
            watchProgressSource = effectiveProgress
        }
        if storedLibrary != effectiveLibrary {
            if effectiveLibrary == rememberedLibrary {
                rememberedLibrarySourceMode = nil
            } else if storedLibrary.providerId != nil {
                rememberedLibrarySourceMode = storedLibrary
            }
            librarySourceMode = effectiveLibrary
        }
    }

    var moreLikeThisSource: MoreLikeThisSource {
        get { option("more_like_this_source", default: .addonCatalog) }
        set { setOption("more_like_this_source", newValue) }
    }

    var continueWatchingDaysCap: Int {
        get { int("continue_watching_days_cap", default: 90) }
        set { setInt("continue_watching_days_cap", newValue) }
    }

    var showMetaComments: Bool {
        get { bool("show_meta_comments", default: false) }
        set { setBool("show_meta_comments", newValue) }
    }

    var showUnairedNextUp: Bool {
        get { bool("show_unaired_next_up", default: false) }
        set { setBool("show_unaired_next_up", newValue) }
    }

    var nextUpFromFurthestEpisode: Bool {
        get { bool("next_up_from_furthest_episode", default: true) }
        set { setBool("next_up_from_furthest_episode", newValue) }
    }

    // Trakt credentials. The Android build bakes Nuvio's own client ID into BuildConfig; a
    // third-party client cannot ship those, so the viewer supplies their own Trakt app.
    var traktClientId: String {
        get { string("trakt_client_id", default: "") }
        set { setString("trakt_client_id", newValue) }
    }

    var traktClientSecret: String {
        get { secureString("trakt_client_secret", default: "") }
        set { setSecureString("trakt_client_secret", newValue) }
    }

    var traktAccessToken: String {
        get { secureString("trakt_access_token", default: "") }
        set { setSecureString("trakt_access_token", newValue) }
    }

    var traktRefreshToken: String {
        get { secureString("trakt_refresh_token", default: "") }
        set { setSecureString("trakt_refresh_token", newValue) }
    }

    var traktUsername: String {
        get { string("trakt_username", default: "") }
        set { setString("trakt_username", newValue) }
    }

    var traktScrobbleEnabled: Bool {
        get { bool("trakt_scrobble_enabled", default: true) }
        set { setBool("trakt_scrobble_enabled", newValue) }
    }

    var isTraktAuthenticated: Bool { !traktAccessToken.isEmpty }
    var canStartTraktAuth: Bool { !traktClientId.isEmpty && !traktClientSecret.isEmpty }

    func clearTraktSession() {
        traktAccessToken = ""
        traktRefreshToken = ""
        traktUsername = ""
    }

    // MARK: - Simkl

    var simklClientId: String {
        get { string("simkl_client_id", default: "") }
        set { setString("simkl_client_id", newValue) }
    }

    var simklAccessToken: String {
        get { secureString("simkl_access_token", default: "") }
        set { setSecureString("simkl_access_token", newValue) }
    }

    var simklUsername: String {
        get { string("simkl_username", default: "") }
        set { setString("simkl_username", newValue) }
    }

    var simklScrobbleEnabled: Bool {
        get { bool("simkl_scrobble_enabled", default: true) }
        set { setBool("simkl_scrobble_enabled", newValue) }
    }

    /// Upstream's `simkl_watched_threshold_percent` (1.2.0-beta.4): where Simkl counts a playback
    /// as watched, 80–100. Sent as `min_progress`; see `SimklCompletion`.
    var simklWatchedThresholdPercent: Int {
        get { SimklCompletion.coercedThreshold(int("simkl_watched_threshold_percent", default: SimklCompletion.defaultThresholdPercent)) }
        set { setInt("simkl_watched_threshold_percent", SimklCompletion.coercedThreshold(newValue)) }
    }

    var isSimklAuthenticated: Bool { !simklAccessToken.isEmpty }
    /// `simkl_anime_id_preference`: whether the seasons of an anime franchise are one title or
    /// several. See `SimklAnimeIdPreference`.
    var simklAnimeIdPreference: SimklAnimeIdPreference {
        get { option("simkl_anime_id_preference", default: .imdb) }
        set { setOption("simkl_anime_id_preference", newValue) }
    }

    var canStartSimklAuth: Bool { !simklClientId.isEmpty }

    /// `simkl_rewatch_mode` (1.2.0-beta.4): how rewatches are recorded on Simkl. Off by default.
    var simklRewatchMode: SimklRewatchMode {
        get { SimklRewatchMode(storage: string("simkl_rewatch_mode", default: SimklRewatchMode.off.rawValue)) }
        set { setString("simkl_rewatch_mode", newValue.rawValue) }
    }

    /// The plan `/users/settings` reports (`free`, `pro`, `vip`), which decides whether rewatches can
    /// be recorded. Upstream keeps it with the sign-in, which never syncs; so does this, through
    /// `SettingsBlob.isExcluded`. Empty until read.
    var simklAccountType: String? {
        get { string("simkl_account_type", default: "").nilIfBlank }
        set { setString("simkl_account_type", newValue ?? "") }
    }

    func clearSimklSession() {
        simklAccessToken = ""
        simklUsername = ""
        simklAccountType = nil
    }

    // MARK: - MDBList

    /// Registered by the viewer at mdblist.com, the way the Trakt and Simkl ids are.
    ///
    /// Upstream reads theirs from `BuildConfig.MDBLIST_CLIENT_ID`, which is blank in public source
    /// — their own `local.example.properties` calls it a *public* client id, so this is a
    /// distribution difference and not a capability one: the same OAuth flow, addressed by an id
    /// the viewer owns. Same arrangement as Premiumize.
    var mdbListClientId: String {
        get { string("mdblist_client_id", default: "") }
        set { setString("mdblist_client_id", newValue) }
    }

    var mdbListAccessToken: String {
        get { secureString("mdblist_access_token", default: "") }
        set { setSecureString("mdblist_access_token", newValue) }
    }

    var mdbListRefreshToken: String {
        get { secureString("mdblist_refresh_token", default: "") }
        set { setSecureString("mdblist_refresh_token", newValue) }
    }

    /// When the access token stops working. MDBList's expire, unlike Simkl's, so this is read
    /// before every authenticated call rather than waiting for a 401.
    var mdbListTokenExpiry: Double {
        get { double("mdblist_token_expiry", default: 0) }
        set { setDouble("mdblist_token_expiry", newValue) }
    }

    var mdbListUsername: String {
        get { string("mdblist_username", default: "") }
        set { setString("mdblist_username", newValue) }
    }

    var mdbListScrobbleEnabled: Bool {
        get { bool("mdblist_scrobble_enabled", default: true) }
        set { setBool("mdblist_scrobble_enabled", newValue) }
    }

    /// Upstream's `mdblist_watched_threshold_percent` (1.2.0-beta.8, f343c42b3): where MDBList
    /// counts a playback as watched, 80–100 and 80 by default, sent as `min_progress` with the
    /// same rules as Simkl's — the credits marker wins when there is one (`SimklCompletion`).
    var mdbListWatchedThresholdPercent: Int {
        get { SimklCompletion.coercedThreshold(int("mdblist_watched_threshold_percent", default: SimklCompletion.defaultThresholdPercent)) }
        set { setInt("mdblist_watched_threshold_percent", SimklCompletion.coercedThreshold(newValue)) }
    }

    var isMDBListAuthenticated: Bool { !mdbListAccessToken.isEmpty }
    var canStartMDBListAuth: Bool { !mdbListClientId.isEmpty }

    func clearMDBListSession() {
        mdbListAccessToken = ""
        mdbListRefreshToken = ""
        mdbListTokenExpiry = 0
        mdbListUsername = ""
    }
}

// MARK: - TMDB (port of TmdbSettingsDataStore)

@Observable
@MainActor
final class TmdbSettingsStore: PreferenceStore {
    init(defaults: UserDefaults = .standard) { super.init(namespace: "tmdb", defaults: defaults) }

    override var secureKeys: Set<String> { ["tmdb_api_key"] }

    var enabled: Bool {
        get { bool("tmdb_enabled", default: false) }
        set { setBool("tmdb_enabled", newValue) }
    }

    var apiKey: String {
        get { secureString("tmdb_api_key", default: "") }
        set { setSecureString("tmdb_api_key", newValue) }
    }

    var language: String {
        get { string("tmdb_language", default: "en-US") }
        set { setString("tmdb_language", newValue) }
    }

    var useArtwork: Bool {
        get { bool("tmdb_use_artwork", default: true) }
        set { setBool("tmdb_use_artwork", newValue) }
    }

    var useBasicInfo: Bool {
        get { bool("tmdb_use_basic_info", default: true) }
        set { setBool("tmdb_use_basic_info", newValue) }
    }

    var useCredits: Bool {
        get { bool("tmdb_use_credits", default: true) }
        set { setBool("tmdb_use_credits", newValue) }
    }

    var useDetails: Bool {
        get { bool("tmdb_use_details", default: true) }
        set { setBool("tmdb_use_details", newValue) }
    }

    var useEpisodes: Bool {
        get { bool("tmdb_use_episodes", default: true) }
        set { setBool("tmdb_use_episodes", newValue) }
    }

    /// `tmdb_use_season_posters`: TMDB's poster for each season, for the season tabs.
    var useSeasonPosters: Bool {
        get { bool("tmdb_use_season_posters", default: false) }
        set { setBool("tmdb_use_season_posters", newValue) }
    }

    var useTrailers: Bool {
        get { bool("tmdb_use_trailers", default: true) }
        set { setBool("tmdb_use_trailers", newValue) }
    }

    var useNetworks: Bool {
        get { bool("tmdb_use_networks", default: true) }
        set { setBool("tmdb_use_networks", newValue) }
    }

    var useProductions: Bool {
        get { bool("tmdb_use_productions", default: true) }
        set { setBool("tmdb_use_productions", newValue) }
    }

    var useReleaseDates: Bool {
        get { bool("tmdb_use_release_dates", default: true) }
        set { setBool("tmdb_use_release_dates", newValue) }
    }

    var useMoreLikeThis: Bool {
        get { bool("tmdb_use_more_like_this", default: true) }
        set { setBool("tmdb_use_more_like_this", newValue) }
    }

    /// `tmdb_modern_home_enabled`: TMDB enrichment of the Home hero in the Modern layout too.
    /// Classic has it whenever TMDB is on; upstream keeps Modern out unless this is set.
    var modernHomeEnabled: Bool {
        get { bool("tmdb_modern_home_enabled", default: false) }
        set { setBool("tmdb_modern_home_enabled", newValue) }
    }

    /// `tmdb_use_collections`: the franchise row on a film's detail page.
    var useCollections: Bool {
        get { bool("tmdb_use_collections", default: true) }
        set { setBool("tmdb_use_collections", newValue) }
    }

    var enrichContinueWatching: Bool {
        get { bool("tmdb_enrich_continue_watching", default: true) }
        set { setBool("tmdb_enrich_continue_watching", newValue) }
    }

    var isUsable: Bool { enabled && !apiKey.trimmingCharacters(in: .whitespaces).isEmpty }
}

// MARK: - MDBList (port of MDBListSettingsDataStore)

@Observable
@MainActor
final class MDBListSettingsStore: PreferenceStore {
    init(defaults: UserDefaults = .standard) { super.init(namespace: "mdblist", defaults: defaults) }

    override var secureKeys: Set<String> { ["mdblist_api_key"] }

    var enabled: Bool {
        get { bool("mdblist_enabled", default: false) }
        set { setBool("mdblist_enabled", newValue) }
    }

    var apiKey: String {
        get { secureString("mdblist_api_key", default: "") }
        set { setSecureString("mdblist_api_key", newValue) }
    }

    var showImdb: Bool {
        get { bool("mdblist_show_imdb", default: true) }
        set { setBool("mdblist_show_imdb", newValue) }
    }

    var showTmdb: Bool {
        get { bool("mdblist_show_tmdb", default: true) }
        set { setBool("mdblist_show_tmdb", newValue) }
    }

    var showTomatoes: Bool {
        get { bool("mdblist_show_tomatoes", default: true) }
        set { setBool("mdblist_show_tomatoes", newValue) }
    }

    var showAudience: Bool {
        get { bool("mdblist_show_audience", default: true) }
        set { setBool("mdblist_show_audience", newValue) }
    }

    var showMetacritic: Bool {
        get { bool("mdblist_show_metacritic", default: true) }
        set { setBool("mdblist_show_metacritic", newValue) }
    }

    var showTrakt: Bool {
        get { bool("mdblist_show_trakt", default: true) }
        set { setBool("mdblist_show_trakt", newValue) }
    }

    var showLetterboxd: Bool {
        get { bool("mdblist_show_letterboxd", default: true) }
        set { setBool("mdblist_show_letterboxd", newValue) }
    }

    var showMal: Bool {
        get { bool("mdblist_show_mal", default: true) }
        set { setBool("mdblist_show_mal", newValue) }
    }

    /// `mdblist_show_on_hero`: the first three enabled ratings on the Home hero, in place of the
    /// IMDb score.
    var showOnHero: Bool {
        get { bool("mdblist_show_on_hero", default: false) }
        set { setBool("mdblist_show_on_hero", newValue) }
    }

    /// `mdblist_rating_order`, every provider the stored list names, in its order.
    var ratingOrder: [MDBListRatingProvider] {
        get { MDBListRatingOrder.providers(ratingOrderTokens) }
        set { setString("mdblist_rating_order", MDBListRatingOrder.replacing(ratingOrderTokens, with: newValue).joined(separator: ",")) }
    }

    private var ratingOrderTokens: [String] {
        MDBListRatingOrder.tokens(storedValue("mdblist_rating_order") as? String)
    }

    /// Upstream's `enabledRatingOrder()`: what the detail hero and Home hero draw, in this order.
    var enabledRatingOrder: [MDBListRatingProvider] {
        ratingOrder.filter(isShown)
    }

    func isShown(_ provider: MDBListRatingProvider) -> Bool {
        switch provider {
        case .imdb: showImdb
        case .trakt: showTrakt
        case .tmdb: showTmdb
        case .tomatoes: showTomatoes
        case .audience: showAudience
        case .letterboxd: showLetterboxd
        case .metacritic: showMetacritic
        case .mal: showMal
        }
    }

    var isUsable: Bool { enabled && !apiKey.trimmingCharacters(in: .whitespaces).isEmpty }
}

// MARK: - Skip intro (port of AnimeSkipSettingsDataStore)

@Observable
@MainActor
final class SkipIntroSettingsStore: PreferenceStore {
    init(defaults: UserDefaults = .standard) {
        super.init(namespace: "skipintro", defaults: defaults)
        migrateAutoSkipKey()
    }

    /// Until 1.0.60 the set lived under a name of ours, `auto_skip_segment_kinds`, so it never
    /// met the Android app's `auto_skip_segment_types` in the synced settings.
    private func migrateAutoSkipKey() {
        guard let old = storedValue("auto_skip_segment_kinds") as? [String] else { return }
        migrating {
            if storedValue("auto_skip_segment_types") == nil {
                let kinds = old.compactMap(SkipSegment.Kind.init(rawValue:))
                setStringList("auto_skip_segment_types", kinds.compactMap(Self.upstreamName).sorted())
            }
            remove("auto_skip_segment_kinds")
        }
    }

    /// Upstream's `AutoSkipSegmentType.storedValue`.
    static func upstreamName(_ kind: SkipSegment.Kind) -> String? {
        switch kind {
        case .intro: return "intro"
        case .recap: return "recap"
        case .outro: return "outro"
        case .movieCredits: return "movie-credits"
        case .mixed, .postCredits: return nil
        }
    }

    static func kind(upstreamName name: String) -> SkipSegment.Kind? {
        SkipSegment.Kind.allUpstreamNamed.first { upstreamName($0) == name }
    }

    var animeSkipEnabled: Bool {
        get { bool("animeskip_enabled", default: false) }
        set { setBool("animeskip_enabled", newValue) }
    }

    var animeSkipClientId: String {
        get { string("animeskip_client_id", default: "") }
        set { setString("animeskip_client_id", newValue) }
    }

    /// Overrides IntroDB's endpoint. Empty means the public one — see
    /// `SkipIntroClient.introDbDefaultBaseURL`. Kept so a self-hosted instance can be pointed at,
    /// not because anything has to be configured for skip marks to work.
    ///
    /// There is deliberately no "AniSkip on/off" here. The official app has no such setting —
    /// AniSkip needs no account and always runs — and an inert toggle that suggests otherwise is
    /// worse than none.
    var introDbApiUrl: String {
        get { string("introdb_api_url", default: "") }
        set { setString("introdb_api_url", newValue) }
    }

    /// Which kinds of segment are jumped without waiting for the button.
    ///
    /// A set rather than a pair of booleans, because the three kinds are genuinely independent:
    /// skipping the outro automatically ejects you from the end of an episode, which is a very
    /// different appetite from skipping an opening. Empty by default, as upstream.
    ///
    /// The `auto_skip_intro` and `auto_skip_outro` keys this replaces were never read by
    /// anything, so nothing is migrated — there is no setting to carry over.
    var autoSkipSegmentKinds: Set<SkipSegment.Kind> {
        get { Set(stringList("auto_skip_segment_types").compactMap(Self.kind(upstreamName:))) }
        set { setStringList("auto_skip_segment_types", newValue.compactMap(Self.upstreamName).sorted()) }
    }

    func autoSkips(_ kind: SkipSegment.Kind) -> Bool {
        autoSkipSegmentKinds.contains(kind)
    }

    func setAutoSkip(_ kind: SkipSegment.Kind, _ enabled: Bool) {
        var kinds = autoSkipSegmentKinds
        if enabled { kinds.insert(kind) } else { kinds.remove(kind) }
        autoSkipSegmentKinds = kinds
    }
}

// MARK: - Stream badges (port of StreamBadgeSettingsDataStore)

@Observable
@MainActor
final class StreamBadgeSettingsStore: PreferenceStore {
    init() { super.init(namespace: "streambadge") }

    var placement: StreamBadgePlacement {
        get { option("stream_badge_placement", default: .inline) }
        set { setOption("stream_badge_placement", newValue) }
    }

    var showAddonLogo: Bool {
        get { bool("show_addon_logo", default: true) }
        set { setBool("show_addon_logo", newValue) }
    }

    var showFileSizeBadges: Bool {
        get { bool("show_file_size_badges", default: true) }
        set { setBool("show_file_size_badges", newValue) }
    }

    var showSeederBadges: Bool {
        get { bool("show_seeder_badges", default: true) }
        set { setBool("show_seeder_badges", newValue) }
    }

    var showCacheBadges: Bool {
        get { bool("show_cache_badges", default: true) }
        set { setBool("show_cache_badges", newValue) }
    }

    /// Imported badge packs. Shares Android's key so a synced account carries its packs across.
    ///
    /// Normalised on the way out as well as in: the value can arrive from sync, where nothing
    /// guarantees the cap or the single-active invariant that every local mutation maintains.
    var rules: StreamBadgeRules {
        get { codable("stream_badge_rules", default: StreamBadgeRules()).normalized() }
        set { setCodable("stream_badge_rules", newValue.normalized()) }
    }

    /// Draw the matched badges over the player chrome as well as on the sources screen.
    ///
    /// Off by default, as upstream has it: a pack is matched against a release name on the sources
    /// screen and against the decoded stream here, and the second is a different claim — worth
    /// opting into rather than appearing unannounced over someone's film.
    var showsInPlayer: Bool {
        get { bool("show_badges_in_player", default: false) }
        set { setBool("show_badges_in_player", newValue) }
    }

    /// Which imported pack feeds the player, by its source URL. Empty means whichever is active,
    /// which is upstream's `forPlayer(sourceUrl)` with a blank argument.
    ///
    /// Stored and honoured, but **not offered as a control here**, which is a deliberate gap. The
    /// value only means something when the player draws from a different pack than the rows do,
    /// and our model already keeps exactly one import active — so the choice this would present
    /// is "the active pack" against "a specific pack", with three packs held. `SettingsOptionRow`
    /// takes a `CaseIterable` enum and cannot list imports anyway, so offering it would mean a
    /// pushed screen for a distinction nobody has asked for. A value arriving from a shared
    /// account is still respected below.
    var playerBadgeSource: String {
        get { string("player_badge_source", default: "") }
        set { setString("player_badge_source", newValue) }
    }

    /// The filters the player draws from: the chosen pack when it is still installed, otherwise
    /// the active one. A pack removed after being chosen must not silently switch the player off.
    ///
    /// Memoised on the stored bytes and the chosen source. The player reads this from its view
    /// body, so without the cache every chrome redraw decoded the packs and recompiled every
    /// regex in them — upstream's "re-decoding badge rules for every batch", in a hotter place.
    var playerFilters: [CompiledStreamBadgeFilter] {
        guard showsInPlayer else { return [] }
        let key = PlayerFilterCacheKey(data: codableData("stream_badge_rules"), source: playerBadgeSource)
        if let cached = playerFilterCache, cached.key == key { return cached.filters }
        let filters = compilePlayerFilters()
        playerFilterCache = (key, filters)
        return filters
    }

    private struct PlayerFilterCacheKey: Equatable {
        let data: Data?
        let source: String
    }
    @ObservationIgnored private var playerFilterCache: (key: PlayerFilterCacheKey, filters: [CompiledStreamBadgeFilter])?

    private func compilePlayerFilters() -> [CompiledStreamBadgeFilter] {
        let all = rules
        guard let chosen = all.imports.first(where: {
            $0.sourceUrl.caseInsensitiveCompare(playerBadgeSource) == .orderedSame
        }) else { return StreamBadgeMatcher.compile(all) }
        return StreamBadgeMatcher.compile(StreamBadgeRules(imports: [chosen]))
    }
}

// MARK: - Trailers (port of TrailerSettingsDataStore)

@Observable
@MainActor
/// Kept, deliberately empty, so the account keeps round-tripping Android's `trailer` namespace.
///
/// Hero trailers cannot exist on this platform: Stremio trailers are YouTube ids, tvOS has no
/// WKWebView, and AVPlayer cannot resolve a YouTube watch page — the same reason
/// `TrailerLauncher` hands off to the YouTube app instead of playing anything itself. So there
/// are no properties here and no settings rows: an inert switch would have been a promise this
/// client cannot keep.
///
/// The store still exists because `PreferenceStore.importFromSync` persists whatever keys arrive
/// and `exportForSync` writes them back out, declared or not. Dropping the namespace from
/// `syncedStores` is what would lose Android's values, not dropping the properties.
final class TrailerSettingsStore: PreferenceStore {
    init() { super.init(namespace: "trailer") }
}
