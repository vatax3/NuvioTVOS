import XCTest
@testable import Nuvio

/// Continue Watching and Details following an open Simkl rewatch run — upstream's
/// `RewatchRunNextUpSeedsTest`, `RewatchRunEpisodeSelectionTest` and `SimklRewatchWriteTest`
/// (1.2.0-beta.4).
@MainActor
final class SimklRewatchFollowTests: XCTestCase {
    private let series = "tt9990001"

    private func run(season: Int, episode: Int, at date: Date) -> RewatchRunPosition {
        RewatchRunPosition(contentId: series, matchKeys: ["imdb:\(series)"], seasonNumber: season, episodeNumber: episode, markedAt: date)
    }

    private func store() -> LibraryStore {
        let store = LibraryStore()
        store.clearProgress(contentId: series)
        store.cache(MetaPreview(id: series, type: .series, rawType: "series", name: "Rewatched"))
        store.cacheEpisodes((1...6).map {
            SeriesEpisodeRef(videoId: "\(series):1:\($0)", season: 1, episode: $0, released: Date(timeIntervalSince1970: 0))
        }, forContentId: series)
        // The whole season watched long ago: the canonical position is the end.
        for number in 1...6 {
            store.markWatched(contentId: series, contentType: "series", videoId: "\(series):1:\(number)", season: 1, episode: number, duration: 100)
        }
        return store
    }

    override func tearDown() async throws {
        let store = LibraryStore()
        store.clearProgress(contentId: series)
        store.rewatchRuns = []
        try await super.tearDown()
    }

    private func nextUp(_ store: LibraryStore) -> ContinueWatchingEntry? {
        store.continueWatching(threshold: 0.95).first { $0.preview.id == series }
    }

    /// `applyRewatchRunPositions`: a run at S01E02 offers S01E03, though every episode is watched.
    func testANewerRunMovesTheRowOntoItsNextStep() {
        let store = store()
        XCTAssertNil(nextUp(store), "a finished season offers nothing without a run")
        store.rewatchRuns = [run(season: 1, episode: 2, at: Date().addingTimeInterval(60))]
        let entry = nextUp(store)
        XCTAssertEqual(entry?.progress.episode, 3)
        XCTAssertEqual(entry?.rewatchRun?.episodeNumber, 2)
    }

    /// The canonical position takes over again as soon as it is newer than the run.
    func testAnOlderRunLeavesTheCanonicalCard() {
        let store = store()
        store.rewatchRuns = [run(season: 1, episode: 2, at: Date(timeIntervalSince1970: 1))]
        XCTAssertNil(nextUp(store)?.rewatchRun)
    }

    /// `withoutLiveRewatchDismissals`: a run wins over a dismissal of its series.
    func testALiveRunOverridesADismissal() {
        let store = store()
        store.rewatchRuns = [run(season: 1, episode: 2, at: Date().addingTimeInterval(60))]
        let entry = store.continueWatching(threshold: 0.95, nextUp: NextUpOptions(dismissedKeys: [series]))
            .first { $0.preview.id == series }
        XCTAssertEqual(entry?.progress.episode, 3)
    }

    // MARK: Optimistic runs

    func testAnOptimisticRunWaitsForTheAccountToCatchUp() {
        let accountRun = run(season: 1, episode: 2, at: Date())
        var optimistic = accountRun
        optimistic.episodeNumber = 3
        XCTAssertFalse(SimklAccountStore.accountCaughtUp([accountRun], with: optimistic))
        var caughtUp = accountRun
        caughtUp.episodeNumber = 3
        XCTAssertTrue(SimklAccountStore.accountCaughtUp([caughtUp], with: optimistic))
        XCTAssertTrue(SimklAccountStore.accountCaughtUp([], with: optimistic), "a run the account no longer has is done")
        var nextSeason = accountRun
        nextSeason.seasonNumber = 2
        nextSeason.episodeNumber = 1
        XCTAssertTrue(SimklAccountStore.accountCaughtUp([nextSeason], with: optimistic), "season order, not the number alone")
        XCTAssertEqual(SimklAccountStore.merge(account: [accountRun], optimistic: [series: optimistic]).first?.episodeNumber, 3)
    }

    // MARK: Details Play (RewatchRunEpisodeSelectionTest)

    func testPlayKeepsTheRunWhenTheLatestMarkIsOlder() {
        let marked = Date(timeIntervalSince1970: 2_000)
        XCTAssertEqual(SimklRewatchRuns.playAction(run: run(season: 1, episode: 2, at: marked), expectedNext: (1, 3), latestMark: (1, 6), latestMarkedAt: marked.addingTimeInterval(-10)), .keep)
    }

    func testPlayAdvancesWhenTheLatestMarkIsTheRunsNextStep() {
        let marked = Date(timeIntervalSince1970: 2_000)
        XCTAssertEqual(SimklRewatchRuns.playAction(run: run(season: 1, episode: 2, at: marked), expectedNext: (1, 3), latestMark: (1, 3), latestMarkedAt: marked.addingTimeInterval(10)), .advance)
    }

    func testPlayRejectsTheRunWhenAWatchMovedPastIt() {
        let marked = Date(timeIntervalSince1970: 2_000)
        XCTAssertEqual(SimklRewatchRuns.playAction(run: run(season: 1, episode: 2, at: marked), expectedNext: (1, 3), latestMark: (2, 1), latestMarkedAt: marked.addingTimeInterval(10)), .reject)
        XCTAssertEqual(SimklRewatchRuns.playAction(run: run(season: 1, episode: 6, at: marked), expectedNext: nil, latestMark: nil, latestMarkedAt: .distantPast), .reject, "a run on the last episode leaves the canonical position")
    }

    // MARK: Episode menu

    func testTheRewatchRowsShowOnlyOnAWatchedEpisodeWhileARunIsOpen() {
        let base = EpisodeOptionsPolicy.Context(isWatched: true, hasProgress: false, isSeasonWatched: false, hasPreviousEpisodes: false)
        XCTAssertFalse(EpisodeOptionsPolicy.actions(for: base).contains(.markRewatched))
        var open = base
        open.hasActiveRewatch = true
        XCTAssertTrue(EpisodeOptionsPolicy.actions(for: open).contains(.markRewatched))
        var rewatched = open
        rewatched.isRewatched = true
        let actions = EpisodeOptionsPolicy.actions(for: rewatched)
        XCTAssertTrue(actions.contains(.unmarkRewatched))
        XCTAssertFalse(actions.contains(.markUnwatched), "a rewatched episode hides the watched mark")
        var unwatched = open
        unwatched.isWatched = false
        XCTAssertFalse(EpisodeOptionsPolicy.actions(for: unwatched).contains(.markRewatched))
    }

    // MARK: Bodies (SimklRewatchWriteTest)

    private func json(_ value: some Encodable) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private let dark = SimklSyncMedia(title: "Dark", year: 2017, ids: ["imdb": "tt5753856"])

    func testTheCloseBodyNamesTheSessionAndAsksThroughTheRewatchLogic() throws {
        let show = try XCTUnwrap((try json(SimklRewatchWriter.closeBody(media: dark, rewatchId: 7482))["shows"] as? [[String: Any]])?.first)
        XCTAssertEqual(show["rewatch_id"] as? Int, 7482)
        XCTAssertEqual(show["rewatch_status"] as? String, "closed")
        XCTAssertEqual(show["is_rewatch"] as? Bool, true)
        XCTAssertNil(show["seasons"])
    }

    func testTheRemovalBodyNamesTheSessionWithoutTheRewatchFlag() throws {
        let item = SimklRewatchWriter.item(media: dark, season: 2, episode: 7, videoId: "tt5753856:2:7")
        let show = try XCTUnwrap((try json(SimklRewatchWriter.removalBody(item, rewatchId: 8975, isMovie: false))["shows"] as? [[String: Any]])?.first)
        XCTAssertEqual(show["rewatch_id"] as? Int, 8975)
        XCTAssertNil(show["is_rewatch"])
        XCTAssertNil(show["status"])
        let season = try XCTUnwrap((show["seasons"] as? [[String: Any]])?.first)
        XCTAssertEqual(((season["episodes"] as? [[String: Any]])?.first)?["number"] as? Int, 7)
    }

    /// The session id rides on the show entry, never on the episode.
    func testAMarkContinuingARunPinsTheSessionOnTheShow() throws {
        let item = SimklRewatchWriter.item(media: dark, season: 2, episode: 7, videoId: nil)
        let show = try XCTUnwrap((try json(SimklRewatchWriter.markBody(item, rewatchId: 21284, isMovie: false))["shows"] as? [[String: Any]])?.first)
        XCTAssertEqual(show["is_rewatch"] as? Bool, true)
        XCTAssertEqual(show["rewatch_id"] as? Int, 21284)
        let episode = try XCTUnwrap(((show["seasons"] as? [[String: Any]])?.first?["episodes"] as? [[String: Any]])?.first)
        XCTAssertNil(episode["rewatch_id"])
    }

    /// `SimklMutationServiceTest`: the count says the write landed.
    func testTheHistoryAnswerSaysHowTheMarkWasBooked() {
        let booked = SimklRewatchWriter.historyAnswer(Data(#"{"added":{"movies":0,"shows":0,"episodes":1,"statuses":[{"response":{"status":"completed","rewatch_id":21284,"rewatch_status":"active"}}]},"not_found":{"movies":[],"shows":[],"episodes":[]}}"#.utf8))
        XCTAssertEqual(booked, .init(addedCount: 1, rewatchId: 21284, rewatchStatus: "active"))
        XCTAssertTrue(booked.recordedRewatch)
        let folded = SimklRewatchWriter.historyAnswer(Data(#"{"added":{"movies":0,"shows":0,"episodes":0,"statuses":[{"response":{"status":"completed","rewatch_id":"21284","rewatch_status":"active"}}]}}"#.utf8))
        XCTAssertEqual(folded.rewatchId, 21284)
        XCTAssertFalse(folded.recordedRewatch, "an active session echoed back with nothing added is not a rewatch")
    }
}
