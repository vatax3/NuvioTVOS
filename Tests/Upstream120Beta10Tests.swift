import XCTest
@testable import Nuvio

/// Rules ported in the 1.2.0-beta.10 parity pass.
final class Upstream120Beta10Tests: XCTestCase {

    // MARK: - Numbered OP/ED with song titles & longer end credits (a71cf5c9c)

    func testChapterSkipMatchesSongTitlesAndLongerCredits() {
        for title in [
            "OP 1 - Crossing Field",
            "Opening: Unravel",
            "OP2 (TV Size)",
            "Opening Theme — \"Cruel Angel's Thesis\"",
            "OP 3 | Song Name"
        ] {
            XCTAssertEqual(ChapterSkipSegments.category(of: title), .opening, title)
        }
        for title in [
            "ED 1 - Secret Base",
            "Ending: Fly Me to the Moon",
            "ED2 (Acoustic)",
            "Ending Credits – Track Name"
        ] {
            XCTAssertEqual(ChapterSkipSegments.category(of: title), .ending, title)
        }
        XCTAssertNil(ChapterSkipSegments.category(of: "The Opening Scene - Part 1"))

        // End credits up to 900s (15 min) are accepted; >900s rejected; openings stay capped at 240s.
        let longCredits = ChapterSkipSegments.segments(
            from: [
                PlayerChapter(start: 0, title: "Feature"),
                PlayerChapter(start: 6_000, title: "End Credits")
            ],
            duration: 6_600
        )
        XCTAssertEqual(longCredits.count, 1)
        XCTAssertEqual(longCredits.first?.kind, .outro)

        let tooLongCredits = ChapterSkipSegments.segments(
            from: [
                PlayerChapter(start: 0, title: "Feature"),
                PlayerChapter(start: 6_000, title: "End Credits")
            ],
            duration: 6_950
        )
        XCTAssertTrue(tooLongCredits.isEmpty)

        let tooLongOpening = ChapterSkipSegments.segments(
            from: [
                PlayerChapter(start: 0, title: "OP 1 - Song"),
                PlayerChapter(start: 300, title: "Part A")
            ],
            duration: 1_500
        )
        XCTAssertTrue(tooLongOpening.isEmpty)
    }

    // MARK: - Newer Next Up beats stale in-progress episode on Details (eb3a0901b)

    func testNextUpAnchorIgnoresStaleInProgressSupersededByNewerCompletion() {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)

        let staleInProgress = WatchProgress(
            contentId: "tt1", contentType: "series", videoId: "tt1:1:5",
            season: 1, episode: 5, positionSeconds: 600, durationSeconds: 2_400, updatedAt: older
        )
        let newerCompletion = WatchProgress(
            contentId: "tt1", contentType: "series", videoId: "tt1:1:6",
            season: 1, episode: 6, positionSeconds: 2_350, durationSeconds: 2_400, updatedAt: newer
        )

        let anchor = NextUpAnchor.resolve(
            furthest: newerCompletion,
            entries: [staleInProgress, newerCompletion],
            threshold: 0.9,
            fromFurthest: true
        )
        XCTAssertEqual(anchor?.videoId, "tt1:1:6")
    }

    // MARK: - Add-on trailer descriptions (6f3fdde9d)

    func testStremioClientMapsTrailerDescriptionsAndSuppressesDuplicateOfName() {
        let trailers = StremioMapper.trailers(
            trailers: [
                MetaTrailerDTO(source: "abc123", type: "Trailer", name: "Official Trailer", ytId: nil, lang: "en", url: nil, title: nil, thumbnail: nil, description: nil),
                MetaTrailerDTO(source: nil, type: "Trailer", name: "Teaser", ytId: nil, lang: nil, url: "https://cdn.example/teaser.mp4", title: nil, thumbnail: nil, description: "Teaser")
            ],
            streams: [
                TrailerStreamDTO(ytId: "abc123", url: nil, title: "Official Trailer", name: nil, thumbnail: nil, description: "4K HDR trailer"),
                TrailerStreamDTO(ytId: nil, url: "https://cdn.example/clip.mp4", title: "Clip", name: nil, thumbnail: "https://cdn.example/clip.jpg", description: "Behind the scenes")
            ]
        )

        XCTAssertEqual(trailers.count, 3)
        XCTAssertEqual(trailers[0].description, "4K HDR trailer")
        // Identical to name -> suppressed
        XCTAssertNil(trailers[1].description)
        XCTAssertEqual(trailers[2].name, "Clip")
        XCTAssertEqual(trailers[2].description, "Behind the scenes")
    }

    // MARK: - NuvioTV User-Agent (05c239e4d)

    func testPluginUserAgentUsesNuvioTVToken() {
        XCTAssertTrue(PluginUserAgent.repository.hasPrefix("NuvioTV/"))
        XCTAssertFalse(PluginUserAgent.repository.contains("Nuvio/"))
        XCTAssertTrue(PluginUserAgent.runtime.contains("NuvioTV/"))
        XCTAssertFalse(PluginUserAgent.runtime.contains(" Nuvio/"))
    }

    // MARK: - Interlaced field-rate frame rate matching (bfed4b4c3)

    func testDisplayModeMatcherDoublesInterlacedFrameRates() {
        XCTAssertEqual(DisplayModeMatcher.displayRate(for: 25.0, isInterlaced: true), 50.0, accuracy: 0.001)
        XCTAssertEqual(DisplayModeMatcher.displayRate(for: 29.97, isInterlaced: true), 59.94, accuracy: 0.001)
        XCTAssertEqual(DisplayModeMatcher.displayRate(for: 30.0, isInterlaced: true), 60.0, accuracy: 0.001)
        XCTAssertEqual(DisplayModeMatcher.displayRate(for: 23.976, isInterlaced: true), 23.976, accuracy: 0.001)
        XCTAssertEqual(DisplayModeMatcher.displayRate(for: 25.0, isInterlaced: false), 25.0, accuracy: 0.001)
        XCTAssertEqual(DisplayModeMatcher.displayRate(for: 50.0, isInterlaced: true), 50.0, accuracy: 0.001)
    }
}
