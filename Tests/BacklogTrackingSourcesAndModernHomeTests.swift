import XCTest
@testable import Nuvio

/// Backlog release 1.0.75: the tracking sources as upstream stores them, and TMDB enrichment of the
/// Home hero. Pinned to 1.2.0-beta.5 (`TraktSettingsDataStore.kt`, `LibraryModels.kt`,
/// `TrackingSourceController.kt`, `TrackingSourceMemoryTest.kt`, `HomeViewModelPresentationPipeline.kt`).
@MainActor
final class BacklogTrackingSourcesAndModernHomeTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func defaults() throws -> UserDefaults {
        let suite = "BacklogTrackingSourcesAndModernHomeTests.\(UUID().uuidString)"
        suites.append(suite)
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    // MARK: Values and defaults (the bytes both apps read)

    func testTheSourcesUseUpstreamsEnumNames() {
        XCTAssertEqual(Set(WatchProgressSource.allCases.map(\.rawValue)), ["TRAKT", "SIMKL", "MDBLIST", "NUVIO_SYNC"])
        XCTAssertEqual(Set(LibrarySourceMode.allCases.map(\.rawValue)), ["LOCAL", "TRAKT", "SIMKL", "MDBLIST"])
    }

    func testBothSourcesDefaultToTraktAndFallBackWhileItIsNotConnected() throws {
        let store = TrackingSettingsStore(defaults: try defaults())
        XCTAssertEqual(store.watchProgressSource, .trakt)
        XCTAssertEqual(store.librarySourceMode, .trakt)
        XCTAssertEqual(TrackingSources.effectiveWatchProgressSource(.trakt, connected: []).rawValue, "NUVIO_SYNC")
        XCTAssertEqual(TrackingSources.effectiveLibrarySourceMode(.trakt, connected: []).rawValue, "LOCAL")
        XCTAssertEqual(TrackingSources.effectiveWatchProgressSource(.trakt, connected: [.trakt]), .trakt)
    }

    func testAStoredLocalProgressSourceBecomesNuvioSync() throws {
        let defaults = try defaults()
        TrackingSettingsStore(defaults: defaults).setString("watch_progress_source", "LOCAL")
        let store = TrackingSettingsStore(defaults: defaults)
        XCTAssertEqual(store.watchProgressSource, .local)
        XCTAssertEqual(store.storedValuesForSync()["watch_progress_source"] as? String, "NUVIO_SYNC")
    }

    // MARK: TrackingSourceMemoryTest

    func testLoggingOutFallsBackAndLoggingBackInRestoresTheChoice() throws {
        let store = TrackingSettingsStore(defaults: try defaults())
        store.watchProgressSource = .trakt
        store.librarySourceMode = .trakt

        store.reconcileSources(connected: [])
        XCTAssertEqual(store.watchProgressSource.rawValue, "NUVIO_SYNC")
        XCTAssertEqual(store.librarySourceMode.rawValue, "LOCAL")
        XCTAssertEqual(store.rememberedWatchProgressSource, .trakt)
        XCTAssertEqual(store.rememberedLibrarySourceMode, .trakt)
        XCTAssertEqual(store.storedValuesForSync()["remembered_watch_progress_source"] as? String, "TRAKT")

        store.reconcileSources(connected: [.trakt])
        XCTAssertEqual(store.watchProgressSource, .trakt)
        XCTAssertEqual(store.librarySourceMode, .trakt)
        XCTAssertNil(store.rememberedWatchProgressSource)
        XCTAssertNil(store.rememberedLibrarySourceMode)
    }

    func testAnotherProviderConnectingKeepsTheFallbackAndTheRememberedChoice() throws {
        let store = TrackingSettingsStore(defaults: try defaults())
        store.watchProgressSource = .local
        store.librarySourceMode = .local
        store.rememberedWatchProgressSource = .trakt
        store.rememberedLibrarySourceMode = .trakt

        store.reconcileSources(connected: [.simkl])

        XCTAssertEqual(store.watchProgressSource, .local)
        XCTAssertEqual(store.librarySourceMode, .local)
        XCTAssertEqual(store.rememberedWatchProgressSource, .trakt)
        XCTAssertEqual(store.rememberedLibrarySourceMode, .trakt)
    }

    func testChoosingASourceByHandForgetsTheRememberedOne() throws {
        let store = TrackingSettingsStore(defaults: try defaults())
        store.watchProgressSource = .local
        store.librarySourceMode = .local
        store.rememberedWatchProgressSource = .trakt
        store.rememberedLibrarySourceMode = .trakt

        store.selectWatchProgressSource(.local)
        store.selectLibrarySourceMode(.local)
        store.reconcileSources(connected: [.trakt])

        XCTAssertEqual(store.watchProgressSource, .local)
        XCTAssertEqual(store.librarySourceMode, .local)
        XCTAssertNil(store.rememberedWatchProgressSource)
        XCTAssertNil(store.rememberedLibrarySourceMode)
    }

    // MARK: TMDB on the Home hero

    func testModernNeedsItsOwnSwitchAndClassicDoesNot() {
        func enabled(_ layout: HomeLayout, modern: Bool, usable: Bool = true, groups: Bool = true) -> Bool {
            HomeHeroEnrichment.isEnabled(
                tmdbUsable: usable, modernHomeEnabled: modern, layout: layout,
                useArtwork: groups, useBasicInfo: groups, useDetails: groups
            )
        }
        XCTAssertTrue(enabled(.classic, modern: false))
        XCTAssertFalse(enabled(.modern, modern: false))
        XCTAssertTrue(enabled(.modern, modern: true))
        XCTAssertFalse(enabled(.classic, modern: true, usable: false))
        XCTAssertFalse(enabled(.classic, modern: true, groups: false))
    }

    func testTheModernOffSwitchIsUpstreamsDefault() throws {
        XCTAssertFalse(TmdbSettingsStore(defaults: try defaults()).modernHomeEnabled)
    }

    private var item: MetaPreview {
        var item = MetaPreview(id: "tt1", type: .movie, rawType: "movie", name: "Addon Title")
        item.poster = "addon-poster.jpg"
        item.background = "addon-bg.jpg"
        item.description = "Addon text"
        item.genres = ["Drama"]
        item.runtime = "99 min"
        return item
    }

    private var enrichment: TMDBClient.Enrichment {
        var enrichment = TMDBClient.Enrichment(tmdbId: 1)
        enrichment.localizedTitle = "Titre localisé"
        enrichment.overview = "TMDB text"
        enrichment.backdrop = "tmdb-bg.jpg"
        enrichment.poster = "tmdb-poster.jpg"
        enrichment.logo = "tmdb-logo.png"
        enrichment.runtimeMinutes = 0
        enrichment.certification = "PG-13"
        enrichment.status = "Released"
        return enrichment
    }

    func testTheLocalisedTitleIsUsedOnModernOnlyAndThePosterNever() {
        let modern = HomeHeroEnrichment.merge(item, with: enrichment, layout: .modern,
                                              useArtwork: true, useBasicInfo: true, useDetails: true)
        XCTAssertEqual(modern.name, "Titre localisé")
        XCTAssertEqual(modern.description, "TMDB text")
        XCTAssertEqual(modern.genres, ["Drama"], "TMDB had no genres, so the addon's stay")
        XCTAssertEqual(modern.background, "tmdb-bg.jpg")
        XCTAssertEqual(modern.logo, "tmdb-logo.png")
        XCTAssertEqual(modern.poster, "addon-poster.jpg")
        XCTAssertEqual(modern.runtime, "99 min", "a zero runtime is no runtime")
        XCTAssertEqual(modern.ageRating, "PG-13")
        XCTAssertEqual(modern.status, "Released")

        let classic = HomeHeroEnrichment.merge(item, with: enrichment, layout: .classic,
                                               useArtwork: true, useBasicInfo: true, useDetails: true)
        XCTAssertEqual(classic.name, "Addon Title")
    }

    func testEachGroupIsAppliedOnlyWhenItsSwitchIsOn() {
        let merged = HomeHeroEnrichment.merge(item, with: enrichment, layout: .modern,
                                              useArtwork: false, useBasicInfo: false, useDetails: true)
        XCTAssertEqual(merged.name, "Addon Title")
        XCTAssertEqual(merged.description, "Addon text")
        XCTAssertEqual(merged.background, "addon-bg.jpg")
        XCTAssertEqual(merged.status, "Released")
    }
}
