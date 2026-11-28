import XCTest
@testable import Nuvio

/// Backlog release 1.0.72: card watched badges, card depth and season posters, each pinned to
/// upstream's literals at 1.2.0-beta.4.
@MainActor
final class BacklogCardsAndSeasonsTests: XCTestCase {

    // MARK: Season posters (MetaMapperTest)

    private func parse(_ json: String) throws -> Meta {
        let response = try JSONDecoder().decode(MetaResponseDTO.self, from: Data(json.utf8))
        return try XCTUnwrap(response.meta.flatMap(StremioMapper.meta(from:)))
    }

    func testKeyedSeasonPostersMapBySeasonNumber() throws {
        let meta = try parse(#"""
        {"meta": {"id": "show", "type": "series", "name": "Show",
          "app_extras": {"seasonPosters": {"0": "specials.jpg", "1": " s1.jpg ", "2": ""}}}}
        """#)
        XCTAssertEqual(meta.seasonPosters, [0: "specials.jpg", 1: "s1.jpg"])
    }

    func testASeasonPosterArrayWithALeadingNullMapsToSpecialsAndRegularSeasons() throws {
        let meta = try parse(#"""
        {"meta": {"id": "show", "type": "series", "name": "Show",
          "videos": [{"id": "s1e1", "season": 1, "episode": 1}, {"id": "s2e1", "season": 2, "episode": 1}],
          "app_extras": {"seasonPosters": [null, "s1.jpg", "s2.jpg"]}}}
        """#)
        XCTAssertEqual(meta.seasonPosters, [1: "s1.jpg", 2: "s2.jpg"])
    }

    func testASeasonPosterArrayMatchingRegularSeasonsSkipsSpecials() throws {
        let meta = try parse(#"""
        {"meta": {"id": "show", "type": "series", "name": "Show",
          "videos": [{"id": "s0e1", "season": 0, "episode": 1}, {"id": "s1e1", "season": 1, "episode": 1},
                     {"id": "s3e1", "season": 3, "episode": 1}],
          "app_extras": {"seasonPosters": ["s1.jpg", "s3.jpg"]}}}
        """#)
        XCTAssertEqual(meta.seasonPosters, [1: "s1.jpg", 3: "s3.jpg"])
    }

    func testAnEpisodeSeasonPosterFallsBackToTheTmdbPathField() throws {
        let meta = try parse(#"""
        {"meta": {"id": "show", "type": "series", "name": "Show", "videos": [
          {"id": "a", "season": 1, "episode": 1, "seasonPoster": "direct.jpg", "season_poster_path": "path.jpg"},
          {"id": "b", "season": 2, "episode": 1, "season_poster_path": " path2.jpg "},
          {"id": "c", "season": 3, "episode": 1, "seasonPoster": " "}]}}
        """#)
        XCTAssertEqual(meta.videos.map(\.seasonPoster), ["direct.jpg", "path2.jpg", nil])
    }

    func testSeasonPosterByNumberIsReadWhenSeasonPostersIsNotKeyed() throws {
        let meta = try parse(#"""
        {"meta": {"id": "show", "type": "series", "name": "Show",
          "app_extras": {"seasonPosterByNumber": {"2": "two.jpg"}}}}
        """#)
        XCTAssertEqual(meta.seasonPosters, [2: "two.jpg"])
    }

    /// `resolveSeasonPosters` and the tab style built from it.
    func testTheTabsPreferTmdbThenTheVideoThenAppExtrasAndFallBackToTheSeriesPoster() {
        var meta = Meta(id: "show", type: .series, rawType: "series", name: "Show")
        meta.poster = "series.jpg"
        meta.videos = [
            Video(id: "1", season: 1, episode: 1, seasonPoster: "video1.jpg"),
            Video(id: "2", season: 2, episode: 1),
            Video(id: "3", season: 3, episode: 1),
        ]
        meta.seasonPosters = [1: "extras1.jpg", 2: "extras2.jpg"]
        XCTAssertNil(MetaDetailsViewModel.seasonPosterTabs(seasons: [1, 2], meta: Meta(id: "x", type: .series, rawType: "series", name: "X"), tmdb: [:]),
                     "no season with a poster keeps the text tabs")
        let tabs = MetaDetailsViewModel.seasonPosterTabs(seasons: [1, 2, 3], meta: meta, tmdb: [2: "tmdb2.jpg"])
        XCTAssertEqual(tabs?[1] ?? nil, "video1.jpg")
        XCTAssertEqual(tabs?[2] ?? nil, "tmdb2.jpg")
        XCTAssertEqual(tabs?[3] ?? nil, "series.jpg")
    }

    func testTmdbSeasonPostersAreW500UrlsForEverySeasonWithAPath() {
        let posters = TMDBClient.seasonPosters([(0, "/sp.jpg"), (1, "/s1.jpg"), (2, nil), (nil, "/x.jpg"), (3, "")])
        XCTAssertEqual(posters, [0: "https://image.tmdb.org/t/p/w500/sp.jpg", 1: "https://image.tmdb.org/t/p/w500/s1.jpg"])
    }

    // MARK: Card depth (CardDepthStyle.kt, CardDepthEffect.kt)

    func testTheDepthDefaultsAreUpstreams() {
        let style = CardDepthStyle.default
        XCTAssertFalse(style.enabled)
        XCTAssertTrue(style.posters && style.continueWatching && style.episodes && style.cast && style.trailers)
        XCTAssertEqual(style.edgeStrength, 0.28)
        XCTAssertEqual(style.sheenStrength, 0.10)
        XCTAssertEqual(style.edgeCoverage, 0)
        XCTAssertFalse(style.isEnabled(.poster), "the master switch gates every surface")
    }

    func testTheRimFadesFromTheTopEdgeByCoverage() {
        var style = CardDepthStyle.default
        style.enabled = true
        style.edgeStrength = 0.5
        style.edgeCoverage = 0.5
        let rim = style.rimAlphas
        XCTAssertEqual(rim[0], 0.5)
        XCTAssertEqual(rim[1], 0.5 * (0.33 + 0.67 * 0.5), accuracy: 1e-9)
        XCTAssertEqual(rim[2], 0.25, accuracy: 1e-9)
        XCTAssertEqual(CardDepthStyle.default.rimAlphas[2], 0, "top only by default")
    }

    func testTheUpstreamPresetsAreItsValues() {
        XCTAssertEqual(CardDepthSettingsSection.edgePresets, [28, 42, 56])
        XCTAssertEqual(CardDepthSettingsSection.sheenPresets, [0, 10, 16])
        XCTAssertEqual(CardDepthSettingsSection.coveragePresets, [0, 50, 100])
    }

    // MARK: Watched badges (movieWatchedStatus)

    func testATitleIsWatchedAsOneItemOrByEveryAiredEpisode() {
        let library = LibraryStore()
        let film = MetaPreview(id: "tt0000901", type: .movie, rawType: "movie", name: "Film")
        let show = MetaPreview(id: "tt0000902", type: .series, rawType: "series", name: "Show")
        let video = MetaPreview(id: "yt_id:abc123", type: .unknown, rawType: "youtube", name: "Sample video")
        defer { [film, show, video].forEach { library.clearProgress(contentId: $0.id) } }

        XCTAssertFalse(library.isTitleWatched(film, threshold: 0.9))
        library.markWatched(contentId: film.id, contentType: "movie", videoId: film.id, season: nil, episode: nil, duration: 100)
        XCTAssertTrue(library.isTitleWatched(film, threshold: 0.9))

        // HomePosterWatchedTest: another one-video type is watched as a whole.
        library.markWatched(contentId: video.id, contentType: "youtube", videoId: video.id, season: nil, episode: nil, duration: 100)
        XCTAssertTrue(library.isTitleWatched(video, threshold: 0.9))

        XCTAssertFalse(library.isTitleWatched(show, threshold: 0.9), "a series with no cached episodes has no badge")
        library.cache(show)
        library.cacheEpisodes((1...2).map {
            SeriesEpisodeRef(videoId: "\(show.id):1:\($0)", season: 1, episode: $0, released: Date(timeIntervalSince1970: 0))
        } + [SeriesEpisodeRef(videoId: "\(show.id):1:3", season: 1, episode: 3, released: .distantFuture)], forContentId: show.id)
        library.markWatched(contentId: show.id, contentType: "series", videoId: "\(show.id):1:1", season: 1, episode: 1, duration: 100)
        XCTAssertFalse(library.isTitleWatched(show, threshold: 0.9))
        library.markWatched(contentId: show.id, contentType: "series", videoId: "\(show.id):1:2", season: 1, episode: 2, duration: 100)
        XCTAssertTrue(library.isTitleWatched(show, threshold: 0.9), "an unaired episode does not hold the badge back")
    }
}
