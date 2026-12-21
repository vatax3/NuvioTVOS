import XCTest
@testable import Nuvio

final class ViewerRatingsTests: XCTestCase {

    // MARK: - Formatting & support rules

    func testFormatRatingMatchesUpstream() {
        XCTAssertEqual(ViewerRatings.format(8.0), "8")
        XCTAssertEqual(ViewerRatings.format(10.0), "10")
        XCTAssertEqual(ViewerRatings.format(8.5), "8.5")
    }

    func testProviderSupportRules() {
        let movie = RatingMediaReference(kind: .movie, contentId: "tt0111161", title: "Shawshank", ids: ["imdb": "tt0111161"])
        let episode = RatingMediaReference(
            kind: .show, contentId: "tt12343534", title: "JJK",
            ids: ["imdb": "tt12343534"],
            episode: .init(season: 2, number: 1)
        )
        let anime = RatingMediaReference(kind: .anime, contentId: "mal:5114", ids: ["mal": "5114"])

        XCTAssertTrue(ViewerRatings.supports(movie, provider: .trakt))
        XCTAssertTrue(ViewerRatings.supports(movie, provider: .simkl))
        XCTAssertTrue(ViewerRatings.supports(movie, provider: .mdblist))

        // Simkl does not support episode ratings.
        XCTAssertTrue(ViewerRatings.supports(episode, provider: .trakt))
        XCTAssertFalse(ViewerRatings.supports(episode, provider: .simkl))
        XCTAssertTrue(ViewerRatings.supports(episode, provider: .mdblist))

        // MAL-only anime is supported by Simkl, not Trakt or MDBList.
        XCTAssertFalse(ViewerRatings.supports(anime, provider: .trakt))
        XCTAssertTrue(ViewerRatings.supports(anime, provider: .simkl))
        XCTAssertFalse(ViewerRatings.supports(anime, provider: .mdblist))
    }

    // MARK: - Trakt wire contract (`TraktRatingsTest.kt`)

    func testTraktRequestBodyAndWriteOutcome() throws {
        let ep = RatingMediaReference(
            kind: .show, contentId: "tt12343534", title: "Jujutsu Kaisen",
            ids: ["imdb": "tt12343534"],
            episode: .init(season: 1, number: 25)
        )
        let bodyData = try XCTUnwrap(TraktRatingsWire.requestBody(media: ep, rating: 7))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        let shows = try XCTUnwrap(json["shows"] as? [[String: Any]])
        let season = try XCTUnwrap((shows.first?["seasons"] as? [[String: Any]])?.first)
        let episode = try XCTUnwrap((season["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual(season["number"] as? Int, 1)
        XCTAssertEqual(episode["number"] as? Int, 25)
        XCTAssertEqual(episode["rating"] as? Int, 7)

        let addedOK = Data(#"{"added":{"episodes":1},"not_found":{"movies":[],"shows":[],"seasons":[],"episodes":[]}}"#.utf8)
        XCTAssertTrue(TraktRatingsWire.isWriteSuccess(removing: false, data: addedOK))

        let notFound = Data(#"{"added":{"movies":0},"not_found":{"movies":[{"ids":{"imdb":"tt0"}}],"shows":[]}}"#.utf8)
        XCTAssertFalse(TraktRatingsWire.isWriteSuccess(removing: false, data: notFound))

        let removedOK = Data(#"{"deleted":{"movies":1},"not_found":{"movies":[]}}"#.utf8)
        XCTAssertTrue(TraktRatingsWire.isWriteSuccess(removing: true, data: removedOK))
    }

    func testTraktMovieAndShowSharingTmdbIdStaySeparate() {
        let data = Data(#"""
        [
          {"rated_at":"2026-12-09T09:00:00Z","rating":9,"type":"movie","movie":{"title":"Shawshank","ids":{"trakt":234,"imdb":"tt0111161","tmdb":278}}},
          {"rated_at":"2026-12-09T09:00:00Z","rating":3,"type":"show","show":{"title":"Some Show","ids":{"trakt":1,"tmdb":278}}}
        ]
        """#.utf8)
        let records = TraktRatingsWire.decodeList(data)
        XCTAssertEqual(records.count, 2)

        let movieRef = RatingMediaReference(kind: .movie, contentId: "tmdb:278", ids: ["tmdb": "278"])
        let showRef = RatingMediaReference(kind: .show, contentId: "tmdb:278", ids: ["tmdb": "278"])
        XCTAssertEqual(records.first(where: { $0.matches(movieRef) })?.rating, 9.0)
        XCTAssertEqual(records.first(where: { $0.matches(showRef) })?.rating, 3.0)
    }

    // MARK: - Simkl wire contract (`SimklRatingsTest.kt`)

    func testSimklRequestBodyBuckets() throws {
        let movie = RatingMediaReference(kind: .movie, contentId: "tt1", title: "Movie", year: 2024, ids: ["imdb": "tt1"])
        let movieObj = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(SimklRatingsWire.requestBody(media: movie, rating: 8))) as? [String: Any])
        let movieItem = try XCTUnwrap((movieObj["movies"] as? [[String: Any]])?.first)
        XCTAssertEqual(movieItem["rating"] as? Int, 8)
        XCTAssertEqual((movieItem["ids"] as? [String: Any])?["imdb"] as? String, "tt1")
        XCTAssertEqual(movieItem["title"] as? String, "Movie")

        let anime = RatingMediaReference(kind: .anime, contentId: "mal:5114", ids: ["mal": "5114"])
        let animeAdd = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(SimklRatingsWire.requestBody(media: anime, rating: 9))) as? [String: Any])
        XCTAssertNotNil(animeAdd["anime"])

        // Upstream rule: removing an anime rating goes under `"shows"` without `"rating"`.
        let animeRemove = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(SimklRatingsWire.requestBody(media: anime, rating: nil))) as? [String: Any])
        let removedItem = try XCTUnwrap((animeRemove["shows"] as? [[String: Any]])?.first)
        XCTAssertNil(removedItem["rating"])

        let show = RatingMediaReference(kind: .show, contentId: "tt2", ids: ["imdb": "tt2"])
        let knownAnime = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(SimklRatingsWire.requestBody(media: show, knownType: .anime, rating: 7))) as? [String: Any])
        XCTAssertNotNil(knownAnime["anime"])
    }

    func testSimklNotFoundCountAndAllItemsDecode() {
        XCTAssertEqual(SimklRatingsWire.notFoundCount(Data(#"{"added":{"movies":1},"not_found":{"movies":[],"shows":[]}}"#.utf8)), 0)
        XCTAssertEqual(SimklRatingsWire.notFoundCount(Data(#"{"added":{"movies":0},"not_found":{"movies":[{"rating":11}]}}"#.utf8)), 1)
        XCTAssertEqual(SimklRatingsWire.notFoundCount(Data()), 0)

        let allItems = Data(#"""
        {
          "movies": [{"user_rating": 6, "user_rated_at": "2026-11-06T10:00:00Z", "movie": {"title": "Movie", "ids": {"imdb": "tt1"}}}],
          "anime": [{"user_rating": 9, "show": {"title": "FMA", "ids": {"mal": 5114}}}]
        }
        """#.utf8)
        let records = SimklRatingsWire.decodeAllItems(allItems)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.first(where: { $0.type == .movie })?.rating, 6.0)
        XCTAssertEqual(records.first(where: { $0.simklMediaType == .anime })?.rating, 9.0)
    }

    // MARK: - MDBList wire contract (`MdbListUserRatingsTest.kt`)

    func testMDBListDecodePrefersPreciseAndSkipsUnreadableRows() throws {
        let raw = Data(#"""
        {
          "movies":[{"rated_at":"2026-09-01T12:00:00Z","rating":9,"rating_precise":8.5,"movie":{"title":"Movie","ids":{"imdb":"tt1","tmdb":1}}}],
          "shows":[{"rated_at":"2026-09-01T12:00:00Z","rating":7,"show":{"ids":{"tmdb":2}}},{"rating":7,"show":{"ids":{"tmdb":3}}}],
          "episodes":[{"rated_at":"2026-09-01T12:00:00Z","rating":10,"rating_precise":null,"episode":{
            "season":1,"number":4,"ids":{"tmdb":500,"tvdb":600},"show":{"ids":{"imdb":"tt9","tmdb":9}}
          }}],
          "pagination":{"next_cursor":"next"}
        }
        """#.utf8)
        let page = try MDBListRatingsWire.decodePage(raw)
        XCTAssertEqual(page.items.map(\.rating), [8.5, 7.0, 10.0])
        let ep = try XCTUnwrap(page.items.first(where: { $0.type == .episode }))
        XCTAssertEqual(ep.ids["imdb"], "tt9")
        XCTAssertEqual(ep.season, 1)
        XCTAssertEqual(ep.episode, 4)
        XCTAssertEqual(ep.episodeTmdbId, 500)
        XCTAssertEqual(page.nextCursor, "next")
    }

    func testMDBListPayloadAndFailureCount() throws {
        let byIdsRef = RatingMediaReference(
            kind: .show, contentId: "tt9", ids: ["imdb": "tt9"],
            episode: .init(season: 1, number: 2, tmdbId: 77)
        )
        let byIds = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(MDBListRatingsWire.requestBody(media: byIdsRef, rating: 8))) as? [String: Any])
        let epItem = try XCTUnwrap((byIds["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual((epItem["ids"] as? [String: Any])?["tmdb"] as? Int64, 77)
        XCTAssertEqual(epItem["rating"] as? Int, 8)

        let byNumbersRef = RatingMediaReference(
            kind: .show, contentId: "tt9", ids: ["imdb": "tt9"],
            episode: .init(season: 1, number: 2)
        )
        let byNumbers = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(MDBListRatingsWire.requestBody(media: byNumbersRef, rating: nil))) as? [String: Any])
        let season = try XCTUnwrap(((byNumbers["shows"] as? [[String: Any]])?.first?["seasons"] as? [[String: Any]])?.first)
        let nestedEp = try XCTUnwrap((season["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual(season["number"] as? Int, 1)
        XCTAssertEqual(nestedEp["number"] as? Int, 2)
        XCTAssertNil(nestedEp["rating"])

        XCTAssertEqual(MDBListRatingsWire.failureCount(Data(#"{"updated":{"movies":1},"not_found":{"movies":[]}}"#.utf8)), 0)
        XCTAssertEqual(MDBListRatingsWire.failureCount(Data(#"{"updated":{},"not_found":{"movies":[{"ids":{"tmdb":1}}]},"errors":[{"error":"bad"}]}"#.utf8)), 2)
        XCTAssertEqual(MDBListRatingsWire.failureCount(Data(#"{"removed":{"movies":0},"not_found":{"movies":1}}"#.utf8)), 1)
    }

    // MARK: - Settings & Episode Options Policy

    func testRatingSourceStorageAndSettingsBlobRouting() {
        let location = SettingsBlob.location(store: "tracking", key: "rating_source")
        XCTAssertEqual(location, SettingsBlob.Location(feature: "trakt_settings", key: "rating_source"))
        XCTAssertFalse(SettingsBlob.isExcluded(location!))
        XCTAssertEqual(SettingsBlob.upstreamType(location!), .string)
        XCTAssertEqual(TrackingProviderId.fromStorage("trakt"), .trakt)
        XCTAssertEqual(TrackingProviderId.fromStorage("MDBLIST"), .mdblist)
        XCTAssertNil(TrackingProviderId.fromStorage(nil))
    }

    func testEpisodeOptionsIncludesRateEpisodeOnlyWhenEnabled() {
        let withoutRating = EpisodeOptionsPolicy.actions(for: .init(
            isWatched: false, hasProgress: false, isSeasonWatched: false,
            hasPreviousEpisodes: false, canOpenComments: false, canRate: false
        ))
        XCTAssertFalse(withoutRating.contains(.rateEpisode))

        let withRating = EpisodeOptionsPolicy.actions(for: .init(
            isWatched: false, hasProgress: false, isSeasonWatched: false,
            hasPreviousEpisodes: false, canOpenComments: false, canRate: true
        ))
        XCTAssertTrue(withRating.contains(.rateEpisode))
    }
}
