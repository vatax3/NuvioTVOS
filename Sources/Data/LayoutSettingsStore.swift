import Foundation
import Observation

/// Port of `LayoutPreferenceDataStore` — home layout, poster metrics, card depth, hero and
/// sidebar behaviour. Keys match the Android preference names.
@Observable
@MainActor
final class LayoutSettingsStore: PreferenceStore {
    init(defaults: UserDefaults = .standard) {
        super.init(namespace: "layout", defaults: defaults)
        migrateContinueWatchingSortMode()
    }

    /// Our old sort values (`RECENT`, `ADDED`, `ALPHA`) are not upstream's, and one left stored
    /// would keep being pushed to a blob the Android app reads. Cleared, which is `DEFAULT`.
    private func migrateContinueWatchingSortMode() {
        guard let raw = storedValue("continue_watching_sort_mode") as? String,
              ContinueWatchingSortMode(rawValue: raw) == nil else { return }
        migrating { remove("continue_watching_sort_mode") }
    }

    // MARK: - Layout choice

    /// `episode_options_overlay_style`: what sits behind the episode options dialog.
    var episodeOptionsOverlayStyle: EpisodeOptionsOverlayStyle {
        get { option("episode_options_overlay_style", default: .blur) }
        set { setOption("episode_options_overlay_style", newValue) }
    }

    var selectedLayout: HomeLayout {
        get { option("selected_layout", default: .modern) }
        set { setOption("selected_layout", newValue) }
    }

    var hasChosenLayout: Bool {
        get { bool("has_chosen_layout", default: false) }
        set { setBool("has_chosen_layout", newValue) }
    }

    // MARK: - Sidebar

    var modernSidebarEnabled: Bool {
        get { bool("modern_sidebar_enabled", default: true) }
        set { setBool("modern_sidebar_enabled", newValue) }
    }

    var modernSidebarBlurEnabled: Bool {
        get { bool("modern_sidebar_blur_enabled", default: true) }
        set { setBool("modern_sidebar_blur_enabled", newValue) }
    }

    /// Port of upstream's `modernSidebarGlass` (`LayoutPreferenceDataStore.kt`, 1.2.0-beta.11):
    /// coupled with `modern_sidebar_blur_enabled` so an earlier blur-on install opens as Dark glass
    /// and toggling off preserves the chosen glass variant in sync.
    var modernSidebarGlass: SidebarGlass {
        get {
            guard modernSidebarBlurEnabled else { return .none }
            return option("modern_sidebar_glass", default: .dark)
        }
        set {
            modernSidebarBlurEnabled = newValue != .none
            if newValue != .none {
                setOption("modern_sidebar_glass", newValue)
            }
        }
    }

    /// No icon column while closed: content runs full width and a leftward move from the edge
    /// brings the menu in. tvOS-only, so it lives under its own key rather than stretching
    /// Android's boolean.
    var sidebarHidden: Bool {
        get { bool("sidebar_hidden", default: false) }
        set { setBool("sidebar_hidden", newValue) }
    }

    /// The choice the settings screen offers. Android's `sidebar_collapsed_by_default` is not
    /// read on tvOS any more — see `SidebarScaffold.updateExpansion`.
    var sidebarCollapsedStyle: SidebarCollapsedStyle {
        get { sidebarHidden ? .hidden : .icons }
        set { sidebarHidden = newValue == .hidden }
    }

    var glassSidePanelEnabled: Bool {
        get { bool("glass_sidepanel_enabled", default: true) }
        set { setBool("glass_sidepanel_enabled", newValue) }
    }

    // MARK: - Hero

    var heroSectionEnabled: Bool {
        get { bool("hero_section_enabled", default: true) }
        set { setBool("hero_section_enabled", newValue) }
    }

    /// `hero_description_auto_scroll_enabled` (upstream 1.1.0-beta.12): scroll a hero
    /// description too long for its lines instead of cutting it off. Off by default, as upstream.
    var heroDescriptionAutoScrollEnabled: Bool {
        get { bool("hero_description_auto_scroll_enabled", default: false) }
        set { setBool("hero_description_auto_scroll_enabled", newValue) }
    }

    var modernHeroFullScreenBackdrop: Bool {
        get { bool("modern_hero_full_screen_backdrop", default: true) }
        set { setBool("modern_hero_full_screen_backdrop", newValue) }
    }

    /// `home_background_mode` (upstream 1.2.0-beta.11): how artwork fills Modern Home behind the
    /// hero and rails (`NORMAL`, `CINEMATIC`, `DOMINANT_COLOR`).
    var homeBackgroundMode: BackgroundMode {
        get { option("home_background_mode", default: .normal) }
        set { setOption("home_background_mode", newValue) }
    }

    /// `detail_background_mode` (upstream 1.2.0-beta.11): how artwork fills Details behind the
    /// hero and sections (`NORMAL`, `CINEMATIC`, `DOMINANT_COLOR`).
    var detailBackgroundMode: BackgroundMode {
        get { option("detail_background_mode", default: .normal) }
        set { setOption("detail_background_mode", newValue) }
    }

    var classicFocusGradientEnabled: Bool {
        get { bool("classic_focus_gradient_enabled", default: true) }
        set { setBool("classic_focus_gradient_enabled", newValue) }
    }

    var heroCatalogKeys: [String] {
        get { stringList("hero_catalog_keys") }
        set { setStringList("hero_catalog_keys", newValue) }
    }

    // MARK: - Poster cards

    var posterCardWidthDp: Int {
        get { int("poster_card_width_dp", default: 126) }
        set { setInt("poster_card_width_dp", newValue) }
    }

    var posterCardHeightDp: Int {
        get { int("poster_card_height_dp", default: 189) }
        set { setInt("poster_card_height_dp", newValue) }
    }

    var posterCardCornerRadiusDp: Int {
        get { int("poster_card_corner_radius_dp", default: 12) }
        set { setInt("poster_card_corner_radius_dp", newValue) }
    }

    var posterLabelsEnabled: Bool {
        get { bool("poster_labels_enabled", default: true) }
        set { setBool("poster_labels_enabled", newValue) }
    }

    /// `show_premieres_in_cw` (upstream 1.2.0-beta.6, 32ddc0a45): premieres of library series in
    /// Continue Watching. On by default.
    var showPremieresInContinueWatching: Bool {
        get { bool("show_premieres_in_cw", default: true) }
        set { setBool("show_premieres_in_cw", newValue) }
    }

    /// `hide_calendar` (upstream 1.2.0-beta.6, 32ddc0a45): the Calendar left out of the menu.
    var hideCalendar: Bool {
        get { bool("hide_calendar", default: false) }
        set { setBool("hide_calendar", newValue) }
    }

    /// `show_library_badge` (upstream 1.2.0-beta.6, 86208c8e6): a bookmark on the posters of titles
    /// in the library. On by default.
    var showLibraryBadge: Bool {
        get { bool("show_library_badge", default: true) }
        set { setBool("show_library_badge", newValue) }
    }

    /// `calendar_view_mode` (upstream 1.2.0-beta.5): Month or Agenda, stored by name.
    var calendarViewMode: CalendarViewMode {
        get { CalendarViewMode(rawValue: string("calendar_view_mode", default: CalendarViewMode.month.rawValue)) ?? .month }
        set { setString("calendar_view_mode", newValue.rawValue) }
    }

    /// `modern_poster_labels_enabled` (upstream 1.2.0-beta.5, 564e23b3). The Modern layout never
    /// drew labels upstream; this is its opt-in, separate from the Classic and Grid setting.
    var modernPosterLabelsEnabled: Bool {
        get { bool("modern_poster_labels_enabled", default: false) }
        set { setBool("modern_poster_labels_enabled", newValue) }
    }

    /// The label setting the selected layout reads.
    var labelsEnabledForSelectedLayout: Bool {
        get { selectedLayout == .modern ? modernPosterLabelsEnabled : posterLabelsEnabled }
        set {
            if selectedLayout == .modern { modernPosterLabelsEnabled = newValue } else { posterLabelsEnabled = newValue }
        }
    }

    var modernLandscapePostersEnabled: Bool {
        get { bool("modern_landscape_posters_enabled", default: false) }
        set { setBool("modern_landscape_posters_enabled", newValue) }
    }

    /// `always_show_landscape_clearlogo`: draw the title's logo on a landscape card instead of
    /// its name. Independent of the Modern-view switch above, because a viewer who wants logos
    /// wants them wherever landscape artwork is drawn.
    var alwaysShowLandscapeClearlogo: Bool {
        get { bool("always_show_landscape_clearlogo", default: false) }
        set { setBool("always_show_landscape_clearlogo", newValue) }
    }

    /// `random_episode_enabled`: makes per-show shuffle available at all. The per-show switches
    /// live in `EpisodeShuffleStore`; this one only decides whether they are offered.
    var randomEpisodeEnabled: Bool {
        get { bool("random_episode_enabled", default: false) }
        set { setBool("random_episode_enabled", newValue) }
    }

    // MARK: - Custom poster artwork

    /// A URL the viewer wrote, with `{imdb_id}`-style placeholders. Empty means the addon's own
    /// artwork, which is the default and the only thing most viewers will ever see.
    ///
    /// Typed on a phone rather than with the remote — see `LocalConfigServer`. A URL with a query
    /// string and half a dozen braces is the clearest case yet for that hand-off.
    var customPosterUrlPattern: String {
        get { string("custom_poster_url_pattern", default: "") }
        set { setString("custom_poster_url_pattern", newValue) }
    }

    /// Which screens the pattern applies to. Empty means all of them — see `CustomPosterScreen`.
    var customPosterEnabledScreens: [String] {
        get { stringList("custom_poster_enabled_screens") }
        set { setStringList("custom_poster_enabled_screens", newValue) }
    }

    /// The pattern to use on one screen, or empty if it is switched off there. Reading it this way
    /// rather than checking the set at each call site means a disabled screen never resolves a URL
    /// it is about to discard.
    func customPosterPattern(for screen: CustomPosterScreen) -> String {
        let pattern = customPosterUrlPattern
        guard !pattern.isEmpty else { return "" }
        return CustomPosterScreen.from(keys: customPosterEnabledScreens).contains(screen)
            ? pattern : ""
    }

    // MARK: - Focused poster expansion

    var focusedPosterBackdropExpandEnabled: Bool {
        get { bool("focused_poster_backdrop_expand_enabled", default: true) }
        set { setBool("focused_poster_backdrop_expand_enabled", newValue) }
    }

    var focusedPosterBackdropExpandDelaySeconds: Int {
        get { int("focused_poster_backdrop_expand_delay_seconds", default: 3) }
        set { setInt("focused_poster_backdrop_expand_delay_seconds", newValue) }
    }

    /// Collections as rails on Home, after the addon catalogues — where Android puts them by
    /// default. Without this they existed only inside the Library's Collections tab, which is
    /// somewhere you have to already know to look.
    var collectionsOnHomeEnabled: Bool {
        get { bool("collections_on_home_enabled", default: true) }
        set { setBool("collections_on_home_enabled", newValue) }
    }

    // MARK: - Library

    /// The library's type tab, kept across launches. Picking "Series" every single time you open
    /// the library is the kind of small tax that only shows up in use, never in a screenshot.
    /// Stored as the raw tab name so the view owns the list of tabs, not the settings layer.
    var libraryFilter: String {
        get { string("library_filter", default: "all") }
        set { setString("library_filter", newValue) }
    }

    /// Same, for the debrid cloud list. Empty means "every type".
    var cloudLibraryTypeFilter: String {
        get { string("cloud_library_type_filter", default: "") }
        set { setString("cloud_library_type_filter", newValue) }
    }

    // MARK: - Card depth

    var cardDepthEnabled: Bool {
        get { bool("card_depth_enabled", default: CardDepthStyle.default.enabled) }
        set { setBool("card_depth_enabled", newValue) }
    }

    var cardDepthPostersEnabled: Bool {
        get { bool("card_depth_posters_enabled", default: true) }
        set { setBool("card_depth_posters_enabled", newValue) }
    }

    var cardDepthContinueWatchingEnabled: Bool {
        get { bool("card_depth_continue_watching_enabled", default: true) }
        set { setBool("card_depth_continue_watching_enabled", newValue) }
    }

    var cardDepthEpisodeCardsEnabled: Bool {
        get { bool("card_depth_episode_cards_enabled", default: true) }
        set { setBool("card_depth_episode_cards_enabled", newValue) }
    }

    var cardDepthCastEnabled: Bool {
        get { bool("card_depth_cast_enabled", default: CardDepthStyle.default.cast) }
        set { setBool("card_depth_cast_enabled", newValue) }
    }

    var cardDepthTrailersEnabled: Bool {
        get { bool("card_depth_trailers_enabled", default: CardDepthStyle.default.trailers) }
        set { setBool("card_depth_trailers_enabled", newValue) }
    }

    /// The three depth sliders are 0–1 here and 0–100 in the Android app, which writes the same
    /// keys; the blob converts them since 1.0.69, and a percentage stored before that is read as one.
    nonisolated static func depthFraction(_ stored: Double) -> Double {
        min(1, max(0, stored > 1 ? stored / 100 : stored))
    }

    var cardDepthEdgeStrength: Double {
        get { Self.depthFraction(double("card_depth_edge_strength", default: CardDepthStyle.defaultEdgeStrength)) }
        set { setDouble("card_depth_edge_strength", newValue) }
    }

    var cardDepthEdgeCoverage: Double {
        get { Self.depthFraction(double("card_depth_edge_coverage", default: CardDepthStyle.defaultEdgeCoverage)) }
        set { setDouble("card_depth_edge_coverage", newValue) }
    }

    var cardDepthSheenStrength: Double {
        get { Self.depthFraction(double("card_depth_sheen_strength", default: CardDepthStyle.defaultSheenStrength)) }
        set { setDouble("card_depth_sheen_strength", newValue) }
    }

    /// `resetCardDepthStyle`: every depth key back to its default, the switch and surfaces too.
    func resetCardDepth() {
        for key in Self.cardDepthKeys { remove(key) }
    }

    nonisolated static let cardDepthKeys = [
        "card_depth_enabled", "card_depth_edge_strength", "card_depth_sheen_strength",
        "card_depth_edge_coverage", "card_depth_posters_enabled", "card_depth_continue_watching_enabled",
        "card_depth_episode_cards_enabled", "card_depth_cast_enabled", "card_depth_trailers_enabled",
    ]

    // MARK: - Catalog presentation

    var catalogAddonNameEnabled: Bool {
        get { bool("catalog_addon_name_enabled", default: true) }
        set { setBool("catalog_addon_name_enabled", newValue) }
    }

    var catalogTypeSuffixEnabled: Bool {
        get { bool("catalog_type_suffix_enabled", default: false) }
        set { setBool("catalog_type_suffix_enabled", newValue) }
    }

    var followAddonsOrder: Bool {
        // Off, as upstream's has always been. On here since the first settings pass (d6fdb15),
        // which made a fresh install ignore every catalogue moved on the Catalog Order screen.
        get { bool("follow_addons_order", default: false) }
        set { setBool("follow_addons_order", newValue) }
    }

    // Ordering and per-catalog enablement live in `AddonStore.catalogOrder`, which is
    // file-backed and already drives `orderedHomeCatalogs`. Mirroring them here as preference
    // keys would give two sources of truth for the same list.

    var customCatalogTitles: [String: String] {
        get { codable("custom_catalog_titles", default: [:]) }
        set { setCodable("custom_catalog_titles", newValue) }
    }

    // MARK: - Continue Watching

    /// `continue_watching_enabled`: hides the rail outright, for a viewer who does not want a
    /// record of what they were halfway through on the first screen of the app.
    var continueWatchingEnabled: Bool {
        get { bool("continue_watching_enabled", default: true) }
        set { setBool("continue_watching_enabled", newValue) }
    }

    var homeRatingsVisibility: HomeRatingsVisibility {
        get { option("home_imdb_ratings_visibility", default: .showAll) }
        set { setOption("home_imdb_ratings_visibility", newValue) }
    }

    var detailRatingsVisibility: DetailRatingsVisibility {
        get { option("detail_imdb_ratings_visibility", default: .showAll) }
        set { setOption("detail_imdb_ratings_visibility", newValue) }
    }

    /// `library_sort_option`: how the saved-titles grid is ordered.
    var librarySortOption: LibrarySortOption {
        get { option("library_sort_option", default: .recentlyAdded) }
        set { setOption("library_sort_option", newValue) }
    }

    var continueWatchingCardStyle: ContinueWatchingCardStyle {
        get { option("continue_watching_card_style", default: .landscape) }
        set { setOption("continue_watching_card_style", newValue) }
    }

    var continueWatchingClickAction: ContinueWatchingClickAction {
        get { option("continue_watching_click_action", default: .stream) }
        set { setOption("continue_watching_click_action", newValue) }
    }

    var continueWatchingSortMode: ContinueWatchingSortMode {
        get { option("continue_watching_sort_mode", default: .default) }
        set { setOption("continue_watching_sort_mode", newValue) }
    }

    var useEpisodeThumbnailsInContinueWatching: Bool {
        get { bool("use_episode_thumbnails_in_cw", default: true) }
        set { setBool("use_episode_thumbnails_in_cw", newValue) }
    }

    var blurContinueWatchingNextUp: Bool {
        get { bool("blur_continue_watching_next_up", default: false) }
        set { setBool("blur_continue_watching_next_up", newValue) }
    }

    var blurUnwatchedEpisodes: Bool {
        get { bool("blur_unwatched_episodes", default: false) }
        set { setBool("blur_unwatched_episodes", newValue) }
    }

    /// `detail_season_posters_enabled`: the season tabs as posters when any season has one.
    var detailSeasonPostersEnabled: Bool {
        get { bool("detail_season_posters_enabled", default: false) }
        set { setBool("detail_season_posters_enabled", newValue) }
    }

    /// `dismissed_next_up_keys`: series the viewer has waved out of the rail.
    var dismissedNextUpKeys: [String] {
        get { stringList("dismissed_next_up_keys") }
        set { setStringList("dismissed_next_up_keys", newValue) }
    }

    var nextUpFromFurthestEpisode: Bool {
        get { bool("next_up_from_furthest_episode", default: true) }
        set { setBool("next_up_from_furthest_episode", newValue) }
    }

    var showUnairedNextUp: Bool {
        get { bool("show_unaired_next_up", default: false) }
        set { setBool("show_unaired_next_up", newValue) }
    }

    // MARK: - Discover & search

    var discoverLocation: DiscoverLocation {
        get { option("discover_location", default: .sidebar) }
        set { setOption("discover_location", newValue) }
    }

    var searchDiscoverEnabled: Bool {
        get { bool("search_discover_enabled", default: true) }
        set { setBool("search_discover_enabled", newValue) }
    }

    // MARK: - Content presentation

    var hideUnreleasedContent: Bool {
        get { bool("hide_unreleased_content", default: false) }
        set { setBool("hide_unreleased_content", newValue) }
    }

    var showFullReleaseDate: Bool {
        get { bool("show_full_release_date", default: false) }
        set { setBool("show_full_release_date", newValue) }
    }

    var detailPageTrailerButtonEnabled: Bool {
        get { bool("detail_page_trailer_button_enabled", default: true) }
        set { setBool("detail_page_trailer_button_enabled", newValue) }
    }

    var preferExternalMetaAddonDetail: Bool {
        get { bool("prefer_external_meta_addon_detail", default: false) }
        set { setBool("prefer_external_meta_addon_detail", newValue) }
    }

    // MARK: - Navigation feel

    var fastHorizontalNavigationEnabled: Bool {
        get { bool("fast_horizontal_navigation_enabled", default: true) }
        set { setBool("fast_horizontal_navigation_enabled", newValue) }
    }

    var smoothBringIntoViewEnabled: Bool {
        get { bool("smooth_bring_into_view_enabled", default: true) }
        set { setBool("smooth_bring_into_view_enabled", newValue) }
    }

    // `memory_only_vertical_scroll` is not carried over: it exists on Android because Compose
    // persists LazyColumn offsets across navigation. SwiftUI rebuilds the stack instead, so the
    // behaviour the preference opts into is already the only behaviour here.
}
