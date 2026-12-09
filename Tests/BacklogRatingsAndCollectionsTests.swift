import XCTest
@testable import Nuvio

/// Backlog release 1.0.74: the MDBList rating order and ratings on the hero, and TMDB's
/// Collections switch. Each pinned to upstream's literals at 1.2.0-beta.5 (`MDBListSettings.kt`,
/// `MDBListSettingsDataStore.kt`, `MDBListRatingsRow.kt`, `TmdbSettingsDataStore.kt`).
@MainActor
final class BacklogRatingsAndCollectionsTests: XCTestCase {
    private var suites: [String] = []

    override func tearDown() {
        for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        suites = []
        super.tearDown()
    }

    private func defaults() throws -> UserDefaults {
        let suite = "BacklogRatingsAndCollectionsTests.\(UUID().uuidString)"
        suites.append(suite)
        return try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    // MARK: Defaults (the bytes both apps read)

    func testTheDefaultOrderIsUpstreams() {
        XCTAssertEqual(
            MDBListRatingProvider.defaultOrder.map(\.rawValue),
            ["imdb", "trakt", "tmdb", "tomatoes", "audience", "letterboxd", "metacritic", "mal"]
        )
    }

    func testEverySourceIsShownByDefaultAndTheHeroIsOff() throws {
        let store = MDBListSettingsStore(defaults: try defaults())
        XCTAssertEqual(MDBListRatingProvider.allCases.filter(store.isShown), MDBListRatingProvider.allCases)
        XCTAssertFalse(store.showOnHero)
        XCTAssertEqual(store.ratingOrder, MDBListRatingProvider.defaultOrder)
    }

    func testCollectionsAreOnByDefault() throws {
        XCTAssertTrue(TmdbSettingsStore(defaults: try defaults()).useCollections)
    }

    // MARK: The stored order

    func testTheOrderIsStoredAsTheirCommaJoinedString() throws {
        let store = MDBListSettingsStore(defaults: try defaults())
        store.ratingOrder = [.mal, .imdb, .trakt, .tmdb, .tomatoes, .audience, .letterboxd, .metacritic]
        XCTAssertEqual(
            store.storedValuesForSync()["mdblist_rating_order"] as? String,
            "mal,imdb,trakt,tmdb,tomatoes,audience,letterboxd,metacritic"
        )
    }

    func testParsingDropsBlanksAndRepeatsAsTheirViewModelDoes() {
        XCTAssertEqual(MDBListRatingOrder.tokens("imdb,,trakt,imdb, ,mal"), ["imdb", "trakt", "mal"])
        XCTAssertEqual(MDBListRatingOrder.tokens(""), [])
        XCTAssertEqual(MDBListRatingOrder.tokens(nil), MDBListRatingProvider.defaultOrder.map(\.rawValue))
    }

    func testAReorderKeepsAProviderThisAppDoesNotKnowInItsSlot() {
        let tokens = ["imdb", "future", "trakt", "tmdb"]
        XCTAssertEqual(MDBListRatingOrder.providers(tokens), [.imdb, .trakt, .tmdb])
        XCTAssertEqual(
            MDBListRatingOrder.replacing(tokens, with: [.trakt, .imdb, .tmdb]),
            ["trakt", "future", "imdb", "tmdb"]
        )
    }

    func testTheEnabledOrderLeavesOutSwitchedOffSources() throws {
        let store = MDBListSettingsStore(defaults: try defaults())
        store.showTrakt = false
        store.showMal = false
        XCTAssertEqual(store.enabledRatingOrder, [.imdb, .tmdb, .tomatoes, .audience, .letterboxd, .metacritic])
    }

    // MARK: The row (MDBListRatingsRow)

    func testTheRowFollowsTheOrderSkipsMissingScoresAndStopsAtTheLimit() {
        var ratings = MDBListRatings()
        ratings.imdb = 7.4
        ratings.tomatoes = 91
        ratings.audience = 88
        ratings.mal = 8.1
        let order: [MDBListRatingProvider] = [.mal, .trakt, .tomatoes, .imdb, .audience]
        XCTAssertEqual(ratings.entries(order: order).map(\.provider), [.mal, .tomatoes, .imdb, .audience])
        XCTAssertEqual(ratings.entries(order: order, maxItems: 3).map(\.provider), [.mal, .tomatoes, .imdb])
    }

    func testFormattingIsTheirs() {
        XCTAssertEqual(MDBListRatingProvider.format(.imdb, 7), "7.0")
        XCTAssertEqual(MDBListRatingProvider.format(.letterboxd, 3.86), "3.9")
        XCTAssertEqual(MDBListRatingProvider.format(.tomatoes, 95), "95")
        XCTAssertEqual(MDBListRatingProvider.format(.mal, 8), "8")
        XCTAssertEqual(MDBListRatingProvider.format(.mal, 8.5), "8.5")
    }
}
