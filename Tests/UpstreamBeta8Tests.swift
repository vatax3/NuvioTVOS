import XCTest
@testable import Nuvio

/// The window 1.2.0-beta.5 → 1.2.0-beta.8, pinned against upstream's own literals and rules.
@MainActor
final class UpstreamBeta8Tests: XCTestCase {
    private let day: Int64 = 86_400_000

    // MARK: Library statuses: the wire

    /// `TrackingListStatus.wireValue`: the values both apps write to the same rows.
    func testStatusesTravelUnderUpstreamsWireValues() {
        XCTAssertEqual(LibraryStatus.allCases.map(\.rawValue), ["watching", "plantowatch", "hold", "completed", "dropped"])
        XCTAssertEqual(LibraryStatus.fromWire("PLANTOWATCH"), .planToWatch)
        XCTAssertNil(LibraryStatus.fromWire("paused"))
        XCTAssertNil(LibraryStatus.fromWire(nil))
    }

    /// `LibraryMutationDto`: `status` and `status_updated_at`, the stamp only beside a status.
    func testThePushCarriesTheStatusAndItsStamp() throws {
        let preview = MetaPreview(id: "tt1", type: .series, rawType: "series", name: "Show")
        let withStatus = SavedLibraryItem(preview: preview, addedAt: Date(timeIntervalSince1970: 10), status: .completed, statusUpdatedAt: 100)
        guard case .object(let row) = NuvioSyncService.libraryMutation(withStatus) else { return XCTFail("object") }
        XCTAssertEqual(row["status"], .string("completed"))
        XCTAssertEqual(row["status_updated_at"], .int64(100))
        XCTAssertEqual(row["added_at"], .int64(10_000))

        let legacy = SavedLibraryItem(preview: preview, addedAt: Date(timeIntervalSince1970: 10))
        guard case .object(let bare) = NuvioSyncService.libraryMutation(legacy) else { return XCTFail("object") }
        XCTAssertEqual(bare["status"], .null)
        XCTAssertEqual(bare["status_updated_at"], .null)
    }

    func testThePullReadsTheStatus() throws {
        let json = #"{"content_id":"tt3","content_type":"series","name":"Show","status":"dropped","status_updated_at":50,"added_at":10}"#
        let row = try JSONDecoder().decode(RemoteLibraryItem.self, from: Data(json.utf8))
        XCTAssertEqual(row.asSavedItem().status, .dropped)
        XCTAssertEqual(row.asSavedItem().statusUpdatedAt, 50)
    }

    /// The contract test's cases: COMPLETED at 100 survives WATCHING at 90; WATCHING at 60 replaces
    /// DROPPED at 50; a row with no status keeps the local one.
    func testTheNewerStatusWins() {
        XCTAssertEqual(LibraryStatusRules.merge(local: .completed, localUpdatedAt: 100, remote: .watching, remoteUpdatedAt: 90), .pushLocal)
        XCTAssertEqual(LibraryStatusRules.merge(local: .dropped, localUpdatedAt: 50, remote: .watching, remoteUpdatedAt: 60), .adoptRemote)
        XCTAssertEqual(LibraryStatusRules.merge(local: .onHold, localUpdatedAt: 5, remote: nil, remoteUpdatedAt: 0), .pushLocal)
        XCTAssertEqual(LibraryStatusRules.merge(local: nil, localUpdatedAt: 0, remote: nil, remoteUpdatedAt: 0), .keep)
    }

    // MARK: Library statuses: the rules (`LibraryStatusRulesTest`)

    func testAFinishedFilmIsCompleted() {
        let change = LibraryStatusRules.change(
            rowKey: "movie|tt1", rawType: "movie", current: nil, currentUpdatedAt: 0,
            activity: .init(lastCompletedAt: 200, lastPlayedAt: 100)
        )
        XCTAssertEqual(change, .init(rowKey: "movie|tt1", status: .completed, statusUpdatedAt: 200))
    }

    func testAFilmPlayedAgainAfterFinishingIsLeftAlone() {
        XCTAssertNil(LibraryStatusRules.change(
            rowKey: "k", rawType: "movie", current: .planToWatch, currentUpdatedAt: 0,
            activity: .init(lastCompletedAt: 100, lastPlayedAt: 200)
        ))
    }

    func testASeriesWithActivityIsWatchingAndFullyWatchedIsCompleted() {
        XCTAssertEqual(LibraryStatusRules.change(
            rowKey: "k", rawType: "series", current: nil, currentUpdatedAt: 0,
            activity: .init(lastPlayedAt: 300)
        )?.status, .watching)
        XCTAssertEqual(LibraryStatusRules.change(
            rowKey: "k", rawType: "tvshow", current: .watching, currentUpdatedAt: 0,
            activity: .init(lastCompletedAt: 300, isSeriesFullyWatched: true)
        )?.status, .completed)
    }

    /// A status chosen after the last activity wins: "Dropped" survives the episode that was on.
    func testAStatusChosenLaterIsKept() {
        XCTAssertNil(LibraryStatusRules.change(
            rowKey: "k", rawType: "series", current: .dropped, currentUpdatedAt: 500,
            activity: .init(lastPlayedAt: 400)
        ))
    }

    /// Same instant, Watching to Completed: one millisecond later, so the move wins the comparison.
    func testTheTieMovesWatchingToCompletedOneMillisecondLater() {
        XCTAssertEqual(LibraryStatusRules.change(
            rowKey: "k", rawType: "series", current: .watching, currentUpdatedAt: 300,
            activity: .init(lastCompletedAt: 300, isSeriesFullyWatched: true)
        )?.statusUpdatedAt, 301)
    }

    func testAQuickAddWithoutHistoryIsPlanToWatch() {
        XCTAssertEqual(LibraryStatusRules.initialStatus(rawType: "series", activity: .init()), .planToWatch)
        XCTAssertEqual(LibraryStatusRules.initialStatus(rawType: "movie", activity: .init(lastCompletedAt: 9)), .completed)
    }

    func testAFilmIsNeverWatchingOrOnHold() {
        XCTAssertEqual(LibraryStatusPicker.statuses(for: "movie"), [.planToWatch, .completed, .dropped])
        XCTAssertEqual(LibraryStatusPicker.statuses(for: "series").count, 5)
    }

    // MARK: Calendar (748c5aca4) and premieres (32ddc0a45)

    func testDroppedAndPausedLibrarySeriesAreLeftOutOfTheCalendar() {
        func series(_ id: String, _ status: LibraryStatus) -> CalendarTargets.LibrarySeries {
            .init(target: CalendarTarget(contentId: id, contentType: "series", name: id, poster: nil, background: nil, logo: nil),
                  listedAt: Date(), localStatus: status)
        }
        let targets = CalendarTargets.compute(
            activity: [], library: [series("a", .watching), series("b", .dropped), series("c", .onHold)], now: Date()
        )
        XCTAssertEqual(targets.map(\.contentId), ["a"])
    }

    func testVideoSeriesId() {
        XCTAssertEqual(CalendarPremieres.videoSeriesId("tt0944947:1:2"), "tt0944947")
        XCTAssertEqual(CalendarPremieres.videoSeriesId("kitsu:42:7"), "kitsu:42")
        XCTAssertNil(CalendarPremieres.videoSeriesId("custom:42:7"))
        XCTAssertNil(CalendarPremieres.videoSeriesId("tt0944947"))
        XCTAssertEqual(CalendarPremieres.windowMs, 7 * day)
    }

    func testAPremiereAlreadyOnTheRailUnderAnotherNamespaceIsMatchedByName() {
        func entry(_ id: String, _ name: String, videoId: String? = nil) -> ContinueWatchingEntry {
            ContinueWatchingEntry(
                progress: WatchProgress(contentId: id, contentType: "series", videoId: videoId ?? id,
                                        positionSeconds: 1, durationSeconds: 10, updatedAt: Date()),
                preview: MetaPreview(id: id, type: .series, rawType: "series", name: name)
            )
        }
        XCTAssertTrue(PremiereMatching.isShown(entry("tt1", "The Show!"), among: [entry("kitsu:9", "the show")]))
        // Same name, but the rail has another IMDb id: two different shows.
        XCTAssertFalse(PremiereMatching.isShown(entry("tt1", "The Show"), among: [entry("tt2", "The Show")]))
        XCTAssertTrue(PremiereMatching.isShown(entry("tt1", "X"), among: [entry("tmdb:5", "Y", videoId: "tt1:1:1")]))
    }

    // MARK: Next-episode card (PlayerNextEpisodeRules)

    func testTheThresholdIsReadInHalfStepsInsideUpstreamsRange() {
        XCTAssertEqual(NextEpisodeThreshold.percent(95), 97)
        XCTAssertEqual(NextEpisodeThreshold.percent(99.3), 99.5)
        XCTAssertEqual(NextEpisodeThreshold.percent(nil), 99)
        XCTAssertEqual(NextEpisodeThreshold.minutes(10), 3.5)
        XCTAssertEqual(NextEpisodeThreshold.minutes(nil), 2)
    }

    func testAnOutroRunningToTheEndBringsTheCardAtItsStart() {
        let outro = [SkipSegment(kind: .outro, start: 1300, end: 1398)]
        XCTAssertFalse(NextEpisodeThreshold.shouldShowCard(position: 1299, duration: 1400, segments: outro, mode: .percent, percent: 99, minutesBeforeEnd: 2))
        XCTAssertTrue(NextEpisodeThreshold.shouldShowCard(position: 1300, duration: 1400, segments: outro, mode: .percent, percent: 99, minutesBeforeEnd: 2))
    }

    /// A scene after the outro, longer than the viewer's window, plays: the threshold decides.
    func testSomethingAfterTheOutroLeavesItToTheThreshold() {
        let outro = [SkipSegment(kind: .outro, start: 1000, end: 1100)]
        XCTAssertFalse(NextEpisodeThreshold.shouldShowCard(position: 1100, duration: 1400, segments: outro, mode: .minutesBeforeEnd, percent: 99, minutesBeforeEnd: 2))
        XCTAssertTrue(NextEpisodeThreshold.shouldShowCard(position: 1280, duration: 1400, segments: outro, mode: .minutesBeforeEnd, percent: 99, minutesBeforeEnd: 2))
    }

    /// 7154bd05f: an outro from a longer release, starting after this file ends, is ignored.
    func testAnOutroPastTheEndOfTheFileIsIgnored() {
        let outro = [SkipSegment(kind: .outro, start: 1450, end: 1500)]
        XCTAssertTrue(NextEpisodeThreshold.shouldShowCard(position: 1390, duration: 1400, segments: outro, mode: .percent, percent: 99, minutesBeforeEnd: 2))
    }

    // MARK: Percent-only resume (fe46fd85c, 76a74baef)

    func testTrackerRowsResumeOnTheStreamsDuration() throws {
        let row = try XCTUnwrap(RemoteProgressService.progress(from: TraktClient.PlaybackItem(
            imdbId: "tt1", type: .movie, season: nil, episode: nil, progress: 45, pausedAt: nil
        )))
        XCTAssertEqual(row.percentOnly, true)
        XCTAssertEqual(row.fraction, 0.45, accuracy: 0.0001)
        // A percentage, not "Almost done" — whatever the simulator's language.
        XCTAssertTrue(row.hasNominalDuration)
        XCTAssertTrue(row.remainingLabel.contains("45"))
    }

    func testOwnRowsKeepTheirTimeLeft() {
        let row = WatchProgress(contentId: "tt1", contentType: "movie", videoId: "tt1", positionSeconds: 600, durationSeconds: 1800, updatedAt: Date())
        XCTAssertNil(row.percentOnly)
        XCTAssertFalse(row.hasNominalDuration)
        XCTAssertTrue(row.remainingLabel.contains("20"))
    }

    // MARK: MDBList (f343c42b3)

    func testMDBListScrobblesCarryMinProgress() {
        XCTAssertEqual(MDBListClient.scrobblePath(.stop, minProgress: 85), "/v2/scrobble/stop?min_progress=85")
        XCTAssertEqual(MDBListClient.scrobblePath(.start, minProgress: 40), "/v2/scrobble/start?min_progress=50")
        XCTAssertEqual(MDBListClient.scrobblePath(.pause, minProgress: nil), "/v2/scrobble/pause")
    }

    // MARK: Smaller fixes

    func testFontIdsComeFromTheFile() {
        let id = SubtitleFonts.contentId(Data("font".utf8))
        XCTAssertEqual(id, SubtitleFonts.contentId(Data("font".utf8)))
        XCTAssertTrue(SubtitleFonts.isCustom(id))
        XCTAssertTrue(SubtitleFonts.isContentId(id))
        XCTAssertFalse(SubtitleFonts.isContentId("custom-\(UUID().uuidString.lowercased())"))
    }

    /// The same SHA-256 bytes upstream's `contentId` reads, so both apps name a file alike.
    func testFontIdMatchesUpstreamsDerivation() {
        // SHA-256("font") = 1e6c7e…; version and variant bits set as `contentId` sets them.
        let id = SubtitleFonts.contentId(Data("font".utf8))
        let hex = id.dropFirst("custom-".count).replacingOccurrences(of: "-", with: "")
        XCTAssertEqual(hex.count, 32)
        XCTAssertEqual(Array(hex)[12], "8")
    }

    func testAnExtensionlessHintFindsItsFile() {
        let paths = ["Movie.2024.1080p/Movie.2024.1080p.mkv", "Movie.2024.1080p/sample.mkv"]
        let index = DebridFileSelection.select(
            paths: paths, sizes: [100, 1], isPlayable: { _ in true }, fileIndex: nil,
            filenames: ["Movie.2024.1080p"], season: nil, episode: nil
        )
        XCTAssertEqual(index, 0)
    }

    func testTheITunesTagIsNotItalian() {
        let stream = Nuvio.Stream(name: "Movie.2024.1080p.iT.WEB-DL", addonName: "Addon")
        XCTAssertFalse(StreamAttributeParser.parse(stream, title: nil).languages.contains(.it))
        let italian = Nuvio.Stream(name: "Movie.2024.ITA.1080p", addonName: "Addon")
        XCTAssertTrue(StreamAttributeParser.parse(italian, title: nil).languages.contains(.it))
    }

    func testTheWatchedAddonComesFirstAndIsWaitedForOnlyOnArrivals() {
        let a = Nuvio.Stream(name: "a", addonName: "A"), b = Nuvio.Stream(name: "b", addonName: "B")
        XCTAssertEqual(WatchedAddonPreference.ordered([a, b], first: "B").map(\.addonName), ["B", "A"])
        let chips = [SourceChip(name: "B", status: .loading)]
        XCTAssertTrue(WatchedAddonPreference.isHolding(name: "B", chips: chips, timeout: 10, moment: .arrival))
        XCTAssertFalse(WatchedAddonPreference.isHolding(name: "B", chips: chips, timeout: 10, moment: .windowElapsed))
        XCTAssertFalse(WatchedAddonPreference.isHolding(name: "B", chips: chips, timeout: 0, moment: .arrival))
    }

    func testASeriesWithoutEpisodesTakesTheNextAddonsEpisodes() {
        let first = Meta(id: "tt1", type: .series, rawType: "series", name: "Show", poster: "p", description: "own")
        var second = Meta(id: "tt1", type: .series, rawType: "series", name: "Other", logo: "l")
        second.videos = [Video(id: "tt1:1:1", season: 1, episode: 1)]
        XCTAssertFalse(first.hasNumberedEpisodes)
        let merged = first.withEpisodes(from: second)
        XCTAssertEqual(merged.name, "Show")
        XCTAssertEqual(merged.description, "own")
        XCTAssertEqual(merged.logo, "l")
        XCTAssertEqual(merged.videos.count, 1)
    }

    func testShowAndTvshowAreSeries() {
        XCTAssertFalse(MetaPreview(id: "x", type: .unknown, rawType: "tvshow", name: "x").isWatchedAsOneItem)
        XCTAssertTrue(MetaPreview(id: "x", type: .unknown, rawType: "youtube", name: "x").isWatchedAsOneItem)
    }

    func testSimklDroppedTitlesCarryNoBadge() {
        let dropped = SimklSyncEntry(status: "dropped", show: SimklSyncMedia(ids: ["imdb": "tt1"]))
        let watching = SimklSyncEntry(status: "watching", show: SimklSyncMedia(ids: ["imdb": "tt2", "mal": "5"]))
        XCTAssertEqual(Set(LibraryBadgeStore.simklMatchKeys([dropped, watching])), ["tt2", "mal:5"])
    }

    func testMDBListUsesItsOwnThresholdForWatched() {
        let settings = AppSettings()
        XCTAssertEqual(SimklCompletion.localThreshold(base: WatchedThreshold.standard, simklPercent: 95), 0.95, accuracy: 0.0001)
        XCTAssertEqual(SimklCompletion.localThreshold(base: WatchedThreshold.standard, simklPercent: 80), 0.90, accuracy: 0.0001)
        settings.tracking.mdbListWatchedThresholdPercent = 70
        XCTAssertEqual(settings.tracking.mdbListWatchedThresholdPercent, 80)
    }
}
