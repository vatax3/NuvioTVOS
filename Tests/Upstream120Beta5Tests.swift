import XCTest
@testable import Nuvio

/// The 1.2.0-beta.5 window: defects of ours found by reading why upstream changed, and the
/// small ports. Upstream's own tests are cited where a case comes from one.
@MainActor
final class Upstream120Beta5Tests: XCTestCase {
    // MARK: Stale resumes (ContinueWatchingNextUpReconciliationTest)

    private let series = "tt9990105"
    private let old = Date(timeIntervalSince1970: 1_700_000_000)

    private func row(_ episode: Int, fraction: Double, at date: Date, season: Int = 1) -> WatchProgress {
        WatchProgress(
            contentId: series, contentType: "series", videoId: "\(series):\(season):\(episode)",
            season: season, episode: episode,
            positionSeconds: 100 * fraction, durationSeconds: 100, updatedAt: date
        )
    }

    private func store(_ rows: [WatchProgress]) -> LibraryStore {
        let store = LibraryStore()
        store.clearProgress(contentId: series)
        store.cache(MetaPreview(id: series, type: .series, rawType: "series", name: "Stale"))
        store.cacheEpisodes((1...10).map {
            SeriesEpisodeRef(videoId: "\(series):1:\($0)", season: 1, episode: $0, released: Date(timeIntervalSince1970: 0))
        }, forContentId: series)
        // `clearProgress` queues the rows as deletions, which `adoptProgress` rightly refuses.
        store.clearPendingProgressDeletions(rows.map(\.videoId))
        store.adoptProgress(rows)
        return store
    }

    override func tearDown() async throws {
        LibraryStore().clearProgress(contentId: series)
        try await super.tearDown()
    }

    private func entry(_ store: LibraryStore, furthest: Bool) -> ContinueWatchingEntry? {
        store.continueWatching(threshold: 0.9, nextUp: NextUpOptions(fromFurthestEpisode: furthest))
            .first { $0.preview.id == series }
    }

    /// E05 abandoned halfway, then E06–E08 finished: the series offers E09, not the old resume.
    func testLaterFinishesRetireAnAbandonedResume() {
        let rows = [row(5, fraction: 0.5, at: old)]
            + (6...8).map { row($0, fraction: 1, at: old.addingTimeInterval(Double($0) * 3600)) }
        for furthest in [false, true] {
            let offered = entry(store(rows), furthest: furthest)
            XCTAssertEqual(offered?.progress.episode, 9, "furthest=\(furthest)")
        }
    }

    /// A resume newer than every finish still speaks for its series.
    func testANewerResumeStays() {
        let rows = [row(3, fraction: 1, at: old), row(4, fraction: 0.5, at: old.addingTimeInterval(3600))]
        XCTAssertEqual(entry(store(rows), furthest: true)?.progress.episode, 4)
        XCTAssertEqual(entry(store(rows), furthest: true)?.progress.positionSeconds, 50)
    }

    /// Furthest on: rewatching an earlier episode does not bury the resume further on.
    func testFurthestKeepsAResumeAheadOfARewatch() {
        let rows = [row(7, fraction: 0.5, at: old), row(2, fraction: 1, at: old.addingTimeInterval(3600))]
        XCTAssertEqual(entry(store(rows), furthest: true)?.progress.episode, 7)
        XCTAssertEqual(entry(store(rows), furthest: true)?.progress.positionSeconds, 50)
    }

    func testTheRuleByItself() {
        let resume = row(5, fraction: 0.5, at: old)
        let later = StaleResume.Completion(season: 1, episode: 2, completedAt: old.addingTimeInterval(1))
        XCTAssertFalse(StaleResume.isActive(resume, completions: [later], fromFurthest: false))
        XCTAssertTrue(StaleResume.isActive(resume, completions: [later], fromFurthest: true))
        let ahead = StaleResume.Completion(season: 2, episode: 1, completedAt: old.addingTimeInterval(1))
        XCTAssertFalse(StaleResume.isActive(resume, completions: [ahead], fromFurthest: true))
        let earlier = StaleResume.Completion(season: 2, episode: 1, completedAt: old.addingTimeInterval(-1))
        XCTAssertTrue(StaleResume.isActive(resume, completions: [earlier], fromFurthest: true))
    }

    // MARK: Show Chapters syncs (ProfileSettingsCredentialPolicyTest, PR #4834)

    func testShowChaptersSyncsWhileDeviceSettingsStayLocal() {
        XCTAssertFalse(SettingsBlob.isExcluded(.init(feature: "player_settings", key: "exo_chapters_enabled")))
        XCTAssertTrue(SettingsBlob.isExcluded(.init(feature: "player_settings", key: "tunneling_enabled")))
    }

    // MARK: Badges from the binge group (StreamBadgeRulesTest, PR #4762)

    private func stream(bingeGroup: String?, filename: String = "Video.mkv") -> Nuvio.Stream {
        var stream = Nuvio.Stream(name: "Video.mkv", title: "Video.mkv", description: "Video.mkv", addonName: "Addon")
        stream.behaviorHints = StreamBehaviorHints(filename: filename)
        stream.behaviorHints?.bingeGroup = bingeGroup
        return stream
    }

    private func badges(_ stream: Nuvio.Stream) -> [String] {
        let filters = StreamBadgeMatcher.compile(StreamBadgeRules(imports: [
            StreamBadgeImport(sourceUrl: "https://example.com/badges.json", filters: [
                StreamBadgeFilter(name: "1080p", pattern: "\\b1080p\\b"),
                StreamBadgeFilter(name: "WEBRip", pattern: "\\bWEBRip\\b")
            ], isActive: true)
        ]))
        return StreamBadgeMatcher.badges(for: stream, attributes: nil, filters: filters).map(\.name)
    }

    func testBadgesMatchTheBingeGroup() {
        XCTAssertEqual(badges(stream(bingeGroup: "aiostreams.viren070.com|1080p|WEBRip")), ["1080p", "WEBRip"])
        XCTAssertEqual(badges(stream(bingeGroup: nil)), [])
        XCTAssertEqual(badges(stream(bingeGroup: " ")), [])
        XCTAssertEqual(badges(stream(bingeGroup: nil, filename: "Video.1080p.mkv")), ["1080p"])
        XCTAssertEqual(
            badges(stream(bingeGroup: "WEBRip".padding(toLength: 1025, withPad: " ", startingAt: 0), filename: "Video.1080p.mkv")),
            ["1080p"]
        )
    }

    // MARK: Show only preferred languages (SubtitleStylePreferredOnlyTest, 83d26625)

    private func sub(_ id: String, _ lang: String) -> Subtitle {
        Subtitle(id: id, url: "https://s/\(id).srt", lang: lang, addonName: nil)
    }

    func testPlaceholdersAreNotLanguages() {
        XCTAssertNil(AppSettings.resolvedTrackLanguage("none"))
        XCTAssertNil(AppSettings.resolvedTrackLanguage("forced"))
        XCTAssertNil(AppSettings.resolvedTrackLanguage(" "))
        XCTAssertEqual(AppSettings.resolvedTrackLanguage("fre"), MediaLanguage.normalise("fre"))
        XCTAssertNotEqual(AppSettings.resolvedTrackLanguage("device"), "device")
    }

    func testTheFilterKeepsTracksOfUnknownLanguage() {
        let tracks = [sub("a", "eng"), sub("b", "fre"), sub("c", ""), sub("d", "und")]
        let kept = SubtitleSelector.order(tracks, preferred: "fr", secondary: "", onlyPreferred: true).map(\.id)
        XCTAssertEqual(kept, ["b", "c", "d"])
    }

    func testNoLanguageMeansNoFilter() {
        let tracks = [sub("a", "eng"), sub("b", "fre")]
        XCTAssertEqual(SubtitleSelector.order(tracks, preferred: "", secondary: "", onlyPreferred: true).count, 2)
    }

    // MARK: Continue Watching blur (ContinueWatchingImageModelTest, d3e3349b)

    func testOnlyAnEpisodeStillIsBlurred() {
        let still = "https://img/still.jpg", backdrop = "https://img/backdrop.jpg"
        XCTAssertTrue(ContinueWatchingCard.blursArtwork(enabled: true, isNextUp: true, shown: still, thumbnail: still, seriesArtwork: [backdrop]))
        XCTAssertFalse(ContinueWatchingCard.blursArtwork(enabled: true, isNextUp: true, shown: backdrop, thumbnail: nil, seriesArtwork: [backdrop]),
                       "the series backdrop, shown for want of a still, spoils nothing")
        XCTAssertFalse(ContinueWatchingCard.blursArtwork(enabled: true, isNextUp: true, shown: backdrop, thumbnail: backdrop, seriesArtwork: [backdrop]),
                       "series artwork handed over as the still")
        XCTAssertFalse(ContinueWatchingCard.blursArtwork(enabled: true, isNextUp: false, shown: still, thumbnail: still, seriesArtwork: []))
        XCTAssertFalse(ContinueWatchingCard.blursArtwork(enabled: false, isNextUp: true, shown: still, thumbnail: still, seriesArtwork: []))
    }

    // MARK: Unicode-aware episode titles (TextNormalizationTest, d13c91b1)

    func testTitlesKeepEveryScript() {
        XCTAssertEqual(EpisodeRemap.normalisedTitle("Pokémon: The Movie!"), "pokemon the movie")
        XCTAssertEqual(EpisodeRemap.normalisedTitle("שָׁלוֹם עולם"), "שלום עולם")
        XCTAssertEqual(EpisodeRemap.normalisedTitle("Пилот"), "пилот")
        XCTAssertEqual(EpisodeRemap.normalisedTitle("Episode 12"), "episode 12")
        XCTAssertEqual(EpisodeRemap.normalisedTitle("  --  "), "")
    }

    // MARK: Crossing the episode row's edge (0c757253)

    func testSeasonEdgeFollowsTabOrderAndStopsAtTheEnds() {
        XCTAssertEqual(SeasonEdge.neighbour(of: 1, in: [1, 2, 3], forward: true), 2)
        XCTAssertEqual(SeasonEdge.neighbour(of: 2, in: [1, 2, 3], forward: false), 1)
        XCTAssertNil(SeasonEdge.neighbour(of: 3, in: [1, 2, 3], forward: true))
        XCTAssertNil(SeasonEdge.neighbour(of: 1, in: [1, 2, 3], forward: false))
        XCTAssertNil(SeasonEdge.neighbour(of: 9, in: [1, 2], forward: true))
    }

    // MARK: External links (StreamAutoPlaySelectorTest, 216ca300)

    func testOnlyNuvioLinksAreExternalStreamsWorthOpening() {
        var link = Nuvio.Stream(name: "Open", addonName: "Addon")
        link.externalUrl = "nuvio://detail/series/tt0944947"
        XCTAssertNotNil(link.nuvioLink)
        XCTAssertFalse(link.isWebOnly)
        var page = Nuvio.Stream(name: "Page", addonName: "Addon")
        page.externalUrl = "https://example.com/watch"
        XCTAssertNil(page.nuvioLink)
        XCTAssertTrue(page.isWebOnly)
        var direct = Nuvio.Stream(name: "File", addonName: "Addon")
        direct.url = "https://cdn.example.com/a.mkv"
        direct.externalUrl = "https://example.com/watch"
        XCTAssertFalse(direct.isWebOnly, "a stream with its own URL is not external")
    }

    // MARK: Subtitles served as ZIP (AutoSyncSubtitleHttpTest, d10939d8, e3df2ce0)

    /// A ZIP of stored entries, built by hand: local headers, central directory, end record.
    private func zip(_ files: [(String, String)]) -> Data {
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16(v >> 16 & 0xFFFF) }
        var body: [UInt8] = [], central: [UInt8] = []
        for (name, text) in files {
            let n = Array(name.utf8), d = Array(text.utf8), offset = body.count
            body += le32(0x04034B50) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0)
                + le32(d.count) + le32(d.count) + le16(n.count) + le16(0) + n + d
            central += le32(0x02014B50) + le16(20) + le16(20) + le16(0) + le16(0) + le16(0) + le16(0)
                + le32(0) + le32(d.count) + le32(d.count) + le16(n.count) + le16(0) + le16(0)
                + le16(0) + le16(0) + le32(0) + le32(offset) + n
        }
        let end = le32(0x06054B50) + le16(0) + le16(0) + le16(files.count) + le16(files.count)
            + le32(central.count) + le32(body.count) + le16(0)
        return Data(body + central + end)
    }

    func testOneSubtitleInAZipIsThatSubtitle() throws {
        let archive = zip([("readme.txt", "x"), ("Movie.srt", "1\n00:00:01,000 --> 00:00:02,000\nHi\n")])
        XCTAssertTrue(SubtitleArchive.isZip(archive))
        let file = try SubtitleArchive.extract(archive, episode: nil)
        XCTAssertEqual(file.name, "Movie.srt")
    }

    func testASeasonPackGivesThePlayingEpisodeOrNothing() throws {
        let archive = zip([
            ("Show.S01E01.srt", "one"), ("Show.S01E02.srt", "two two"), ("__MACOSX/._Show.S01E02.srt", "junk")
        ])
        XCTAssertEqual(try SubtitleArchive.extract(archive, episode: .init(season: 1, episode: 1)).name, "Show.S01E01.srt")
        XCTAssertThrowsError(try SubtitleArchive.extract(archive, episode: .init(season: 1, episode: 5))) {
            XCTAssertEqual($0 as? SubtitleArchive.Failure, .noSubtitle)
        }
        XCTAssertEqual(try SubtitleArchive.extract(archive, episode: nil).name, "Show.S01E02.srt", "largest without an episode")
    }

    func testEpisodeTags() {
        XCTAssertEqual(SubtitleArchive.EpisodeTag.parse("x.S02E03E04.srt"), .init(season: 2, episodes: [3, 4]))
        XCTAssertEqual(SubtitleArchive.EpisodeTag.parse("x.2x07.srt"), .init(season: 2, episodes: [7]))
        XCTAssertEqual(SubtitleArchive.EpisodeTag.parse("x - E12.srt"), .init(season: nil, episodes: [12]))
        XCTAssertNil(SubtitleArchive.EpisodeTag.parse("Movie.2024.1080p.srt"))
    }

    /// Made by Python's `zipfile` with DEFLATE, which is what real archives use.
    func testADeflatedEntryInflates() throws {
        let archive = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAgIADhvhV1tLAHJLQAAAFIAAAAWAAAAUG9rw6ltb24uUzAxRTAxLmZyLnNydDPkMjCwAiFDHQMDAwVdXTsFqIARSIDLKT8vK7+0SOHwAoWS/NJiHYUkAgJcAFBLAQIUAxQAAAgIADhvhV1tLAHJLQAAAFIAAAAWAAAAAAAAAAAAAACAAQAAAABQb2vDqW1vbi5TMDFFMDEuZnIuc3J0UEsFBgAAAAABAAEARAAAAGEAAAAAAA=="))
        let file = try SubtitleArchive.extract(archive, episode: .init(season: 1, episode: 1))
        XCTAssertTrue(String(decoding: file.data, as: UTF8.self).contains("Bonjour à tous"))
    }

    // MARK: Runtime units (aeddda7f)

    func testRuntimeIsFormattedInTheViewersLanguage() {
        XCTAssertNil(RuntimeFormat.minutes(0))
        XCTAssertEqual(RuntimeFormat.minutes(80, locale: Locale(identifier: "en_US")), "1h 20m")
        XCTAssertEqual(RuntimeFormat.minutes(45, locale: Locale(identifier: "en_US")), "45m")
        XCTAssertNotEqual(RuntimeFormat.minutes(80, locale: Locale(identifier: "fr_FR")), "1h 20m")
    }

    // MARK: ClearKey (StreamClearKeysTest, PartyStreamTest; 89520996, c32f495e, 3a40ffb1)

    private let kid = "0123456789abcdef0123456789abcdef"
    private let key = "fedcba9876543210fedcba9876543210"

    func testClearKeysAcceptEveryShapeAndDropBadPairs() {
        let pair = "\(kid):\(key)"
        XCTAssertEqual(ClearKeys.normalise(.object([kid: .string(key)])), pair)
        XCTAssertEqual(ClearKeys.normalise(.array([.object(["kid": .string(kid), "k": .string(key)])])), pair)
        XCTAssertEqual(ClearKeys.normalise(.string("\(kid.uppercased()):\(key), bad:pair")), pair)
        // A UUID-dashed kid and a base64url key name the same pair.
        let dashed = "01234567-89ab-cdef-0123-456789abcdef"
        let base64url = Data((0..<16).map { _ in UInt8(0xFF) }).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(ClearKeys.normalise(.object([dashed: .string(base64url)])), "\(kid):\(String(repeating: "f", count: 32))")
        XCTAssertNil(ClearKeys.normalise(.string("abcd:ef")))
        XCTAssertNil(ClearKeys.normalise(.int(3)))
    }

    func testMpvGetsBothDemuxerOptions() {
        let options = ClearKeys.lavfOptions("\(kid):\(key)")
        XCTAssertEqual(options, "cenc_decryption_keys=%65%\(kid)=\(key),decryption_keys=%65%\(kid)=\(key)")
    }

    func testAClearKeyStreamGoesToMpvAndNowhereElse() {
        let context = PlayerEngineRouting.Context(
            setting: .aether, availability: .init(aether: true, mpv: true), hasClearKeys: true
        )
        XCTAssertEqual(PlayerEngineRouting.engine(for: context), .mpv)
        XCTAssertNil(PlayerEngineRouting.fallback(after: .mpv, context: context, invitesAnotherEngine: true, automaticSwitchEnabled: true))
    }

    func testThePartyStreamCarriesTheHostsKeysUnderTheirName() throws {
        let stream = PartyStream(mediaKey: "movie|tt1||", url: "https://cdn.example/a.mpd", clearKeys: "\(kid):\(key)")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(stream)) as? [String: Any])
        XCTAssertEqual(json["clear_keys"] as? String, "\(kid):\(key)")
        let without = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(PartyStream(mediaKey: "m", url: "u"))) as? [String: Any])
        XCTAssertNil(without["clear_keys"], "absent, not null")
        let decoded = try JSONDecoder().decode(PartyStream.self, from: Data(#"{"media_key":"m","url":"u","headers":{},"response_headers":{},"addon_name":"","addon_id":"","clear_keys":"\#(kid):\#(key)"}"#.utf8))
        XCTAssertEqual(decoded.asStream().behaviorHints?.clearKeys, "\(kid):\(key)")
    }
}
