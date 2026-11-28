import XCTest
@testable import Nuvio

/// Upstream's `SimklRewatchRunsTest` and the rewatch half of `SimklSyncEngineTest` (1.2.0-beta.4).
final class SimklRewatchRunsTests: XCTestCase {
    private static let old = "2026-03-01T20:00:00Z"
    private static let newer = "2026-08-01T20:00:00Z"

    private struct Marked {
        var season: Int
        var episode: Int
        var watchedAt = SimklRewatchRunsTests.old
    }

    private func row(_ rewatched: [Marked], isRewatch: Bool = true, status: String? = "active") -> SimklSyncEntry {
        SimklSyncEntry(
            mediaType: .shows,
            lastWatchedAt: rewatched.map(\.watchedAt).max(),
            status: "completed",
            show: SimklSyncMedia(title: "Dark", year: 2017, ids: ["simkl": "39687", "imdb": "tt5753856"]),
            seasons: Dictionary(grouping: rewatched, by: \.season).sorted { $0.key < $1.key }.map { season, episodes in
                SimklSyncSeason(number: season, episodes: episodes.map { SimklSyncEpisode(number: $0.episode, watchedAt: $0.watchedAt) })
            },
            isRewatch: isRewatch,
            rewatchId: isRewatch ? 4711 : nil,
            rewatchStatus: isRewatch ? status : nil
        )
    }

    private func runs(_ rewatched: [Marked]) -> [RewatchRunPosition] {
        SimklRewatchRuns.derive(from: [row(rewatched)])
    }

    func testTwoConsecutiveRewatchedEpisodesAreARun() throws {
        let run = try XCTUnwrap(runs([Marked(season: 2, episode: 6), Marked(season: 2, episode: 7, watchedAt: Self.newer)]).first)
        XCTAssertEqual(run.contentId, "tt5753856")
        XCTAssertEqual(run.seasonNumber, 2)
        XCTAssertEqual(run.episodeNumber, 7)
        XCTAssertEqual(run.markedAt, SimklTime.parse(Self.newer))
        XCTAssertTrue(run.matchKeys.contains("imdb:tt5753856"))
        XCTAssertTrue(run.matchKeys.contains("simkl:39687"))
        XCTAssertTrue(run.matches("simkl:39687"))
        XCTAssertTrue(run.matches("TT5753856"))
        XCTAssertFalse(run.matches("tmdb:1"))
        XCTAssertFalse(run.matches(nil))
    }

    func testAGapDoesNotJoinTheChainAndTheNewestEpisodeStillRuns() throws {
        let run = try XCTUnwrap(runs([Marked(season: 2, episode: 6), Marked(season: 2, episode: 9, watchedAt: Self.newer)]).first)
        XCTAssertEqual([run.seasonNumber, run.episodeNumber], [2, 9])
    }

    func testASeasonBoundaryBreaksTheChain() throws {
        let run = try XCTUnwrap(runs([Marked(season: 1, episode: 5), Marked(season: 2, episode: 1, watchedAt: Self.newer)]).first)
        XCTAssertEqual([run.seasonNumber, run.episodeNumber], [2, 1])
    }

    func testTheNewestEpisodeDecidesWhichChainIsTheRun() throws {
        let run = try XCTUnwrap(runs([
            Marked(season: 1, episode: 1), Marked(season: 1, episode: 2), Marked(season: 3, episode: 4, watchedAt: Self.newer),
        ]).first)
        XCTAssertEqual([run.seasonNumber, run.episodeNumber], [3, 4])
    }

    func testSeveralRunningRowsOfTheSameSeriesAreReadTogether() {
        let rows = [row([Marked(season: 1, episode: 1)]), row([Marked(season: 1, episode: 2, watchedAt: Self.newer)])]
        let runs = SimklRewatchRuns.derive(from: rows)
        XCTAssertEqual(runs.count, 1)
        XCTAssertEqual(runs.first?.episodeNumber, 2)
    }

    func testASessionTheAccountClosedIsNotTheRun() {
        XCTAssertTrue(SimklRewatchRuns.derive(from: [row([Marked(season: 1, episode: 1), Marked(season: 1, episode: 2)], status: "closed")]).isEmpty)
    }

    /// Simkl opens a fresh session when an episode is rewatched days later: the running one decides.
    func testTheRunningSessionDecidesAndAClosedOneBesideItIsNotRead() throws {
        let rows = [
            row((1...5).map { Marked(season: 1, episode: $0) }, status: "closed"),
            row([Marked(season: 1, episode: 1, watchedAt: Self.newer)], status: "active"),
        ]
        let run = try XCTUnwrap(SimklRewatchRuns.derive(from: rows).first)
        XCTAssertEqual([run.seasonNumber, run.episodeNumber], [1, 1])
        XCTAssertEqual(run.markedAt, SimklTime.parse(Self.newer))
    }

    func testACanonicalRowIsNotARewatch() {
        XCTAssertTrue(SimklRewatchRuns.derive(from: [row([Marked(season: 2, episode: 6)], isRewatch: false)]).isEmpty)
    }

    func testOnlyTheRunningSessionsAreKeptFromARead() {
        let kept = SimklRewatchRuns.running([
            row([Marked(season: 1, episode: 1)]),
            row([Marked(season: 1, episode: 2)], status: "closed"),
            row([Marked(season: 1, episode: 3)], isRewatch: false),
        ])
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept.first?.seasons.first?.episodes.first?.number, 1)
    }

    func testTheRunningSessionTellsWhichEpisodesARunHasRewatched() {
        let rows = [
            row([Marked(season: 2, episode: 6), Marked(season: 2, episode: 7, watchedAt: Self.newer)]),
            row([Marked(season: 2, episode: 5)], status: "closed"),
            row([Marked(season: 3, episode: 1)], isRewatch: false),
        ]
        let expected: Set<SimklRewatchRuns.EpisodeNumber> = [.init(season: 2, episode: 6), .init(season: 2, episode: 7)]
        XCTAssertEqual(SimklRewatchRuns.rewatchedCatalogueEpisodes(of: "tt5753856", in: rows), expected)
        XCTAssertEqual(SimklRewatchRuns.rewatchedCatalogueEpisodes(of: "TT5753856", in: rows), expected)
        XCTAssertTrue(SimklRewatchRuns.rewatchedCatalogueEpisodes(of: "tt0000000", in: rows).isEmpty)
    }

    /// An anime season listed as its own item numbers from 1; the TVDB mapping places it.
    func testTheCatalogueNumberingComesFromTheTVDBMapping() {
        var entry = row([Marked(season: 1, episode: 3)])
        entry.seasons[0].episodes[0].tvdb = SimklEpisodeMapping(season: 2, episode: 15)
        XCTAssertEqual(SimklRewatchRuns.derive(from: [entry]).first.map { [$0.seasonNumber, $0.episodeNumber] }, [2, 15])
    }

    func testADeltaReplacesTheRowsOfTheItemsItNames() {
        let stored = [row([Marked(season: 1, episode: 1)])]
        var closed = row([Marked(season: 1, episode: 1)], status: "closed")
        closed.rewatchId = 4711
        XCTAssertTrue(SimklRewatchRuns.merge(read: [closed], stored: stored).isEmpty)
        XCTAssertEqual(SimklRewatchRuns.merge(read: [], stored: stored).count, 1)
    }

    func testTheSessionHoldingAnEpisodeIsTheOneARemovalNames() {
        let dark = SimklSyncMedia(title: "Dark", ids: ["imdb": "tt5753856"])
        let rows = [row([Marked(season: 1, episode: 1), Marked(season: 1, episode: 2)])]
        XCTAssertEqual(SimklRewatchRuns.activeSessionId(for: dark, season: 1, episode: 2, in: rows), 4711)
        XCTAssertNil(SimklRewatchRuns.activeSessionId(for: dark, season: 2, episode: 2, in: rows))
        XCTAssertEqual(SimklRewatchRuns.activeSessionId(for: dark, in: rows), 4711)
    }

    // MARK: Wire

    /// `REWATCH_SESSIONS_FIXTURE`: numeric ids, the rewatch fields, one run at episode 2.
    func testSidecarRowsDecodeTheRewatchFieldsAndTurnIntoARun() throws {
        let json = """
        {"shows":[{"is_rewatch":true,"rewatch_id":4711,"rewatch_status":"active","last_watched_at":"2026-08-01T20:10:00Z","status":"completed","show":{"title":"Dark","year":2017,"ids":{"simkl":39687,"imdb":"tt5753856"}},"seasons":[{"number":1,"episodes":[{"number":1,"watched_at":"2026-08-01T20:00:00Z"},{"number":2,"watched_at":"2026-08-01T20:10:00Z"}]}]}]}
        """
        let sessions = try JSONDecoder().decode(SimklAllItems.self, from: Data(json.utf8)).entries(for: .shows)
        let session = try XCTUnwrap(sessions.first)
        XCTAssertEqual(session.mediaType, .shows)
        XCTAssertTrue(session.isRewatch)
        XCTAssertEqual(session.rewatchId, 4711)
        XCTAssertEqual(session.rewatchStatus, "active")
        XCTAssertEqual(session.show?.ids["simkl"], "39687")
        XCTAssertEqual(SimklRewatchRuns.derive(from: sessions).first?.episodeNumber, 2)
    }

    func testAnEmptyAnswerIsNoRows() throws {
        let items = try JSONDecoder().decode(SimklAllItems.self, from: Data("[]".utf8))
        XCTAssertTrue(items.presentTypes.isEmpty)
    }

    func testAStoredSnapshotKeepsItsRewatchFields() throws {
        var snapshot = SimklSyncSnapshot(isInitialized: true, watermark: "v1")
        snapshot.rewatchSessions = [row([Marked(season: 2, episode: 6)])]
        snapshot.rewatchRuns = SimklRewatchRuns.derive(from: snapshot.rewatchSessions)
        let decoded = try JSONDecoder().decode(SimklSyncSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(decoded, snapshot)
    }

    /// The session read asks for `allow_rewatch`; the library read never does.
    func testOnlyTheSessionReadCarriesTheRewatchFlag() {
        let library = SimklAPISyncRemote.url("/sync/all-items/shows", query: [("extended", "full_anime_seasons"), ("include_all_episodes", "yes")])
        XCTAssertFalse(library.contains("allow_rewatch"))
        XCTAssertTrue(SimklAPISyncRemote.url("/sync/all-items/shows", query: [("allow_rewatch", "yes"), ("date_from", "v1")])
            .hasSuffix("/sync/all-items/shows?allow_rewatch=yes&date_from=v1"))
    }
}

/// The engine against a fake account: upstream's `SimklSyncEngineTest` rewatch cases.
final class SimklSyncEngineTests: XCTestCase {
    private actor Recorder {
        var calls: [String] = []
        func record(_ call: String) { calls.append(call) }
    }

    private struct Remote: SimklSyncRemote {
        let recorder: Recorder
        var watermark = "v1"
        var sessions: [SimklSyncEntry] = []
        var failsSessions = false

        func activities() async throws -> SimklActivities {
            await recorder.record("activities")
            return SimklActivities(all: watermark)
        }

        func allItems(_ request: SimklAllItemsRequest) async throws -> SimklAllItems {
            await recorder.record("items:\(request)")
            return SimklAllItems()
        }

        func rewatchSessions(dateFrom: String?) async throws -> [SimklSyncEntry] {
            await recorder.record("sessions:\(dateFrom ?? "-")")
            if failsSessions { throw URLError(.notConnectedToInternet) }
            return sessions
        }
    }

    private func session(_ episodes: [Int]) -> SimklSyncEntry {
        SimklSyncEntry(
            mediaType: .shows,
            lastWatchedAt: "2026-08-01T20:00:00Z",
            show: SimklSyncMedia(title: "Dark", ids: ["imdb": "tt5753856"]),
            seasons: [SimklSyncSeason(number: 1, episodes: episodes.map { SimklSyncEpisode(number: $0, watchedAt: "2026-08-01T20:0\($0):00Z") })],
            isRewatch: true, rewatchId: 1, rewatchStatus: "active"
        )
    }

    func testTheInitialSyncReadsActivitiesFirstAndTheSessionsWhole() async throws {
        let recorder = Recorder()
        let engine = SimklSyncEngine(remote: Remote(recorder: recorder, sessions: [session([1, 2])]), mode: .automatic, accountType: "vip")
        let snapshot = try await engine.synchronize(SimklSyncSnapshot())
        let calls = await recorder.calls
        XCTAssertEqual(calls.first, "activities")
        XCTAssertEqual(calls.last, "sessions:-")
        XCTAssertEqual(snapshot.rewatchRuns.first?.episodeNumber, 2)
        XCTAssertTrue(snapshot.rewatchSessionsComplete)
    }

    func testOffKeepsEveryRunAndSessionOut() async throws {
        let recorder = Recorder()
        let engine = SimklSyncEngine(remote: Remote(recorder: recorder, sessions: [session([1])]), mode: .off, accountType: "vip")
        let snapshot = try await engine.synchronize(SimklSyncSnapshot())
        XCTAssertTrue(snapshot.rewatchRuns.isEmpty)
        let calls = await recorder.calls
        XCTAssertFalse(calls.contains { $0.hasPrefix("sessions") })
    }

    func testAFreePlanSkipsTheReadAndDropsStoredRuns() async {
        var stored = SimklSyncSnapshot(isInitialized: true, watermark: "v0")
        stored.rewatchSessions = [session([1])]
        stored.rewatchRuns = SimklRewatchRuns.derive(from: stored.rewatchSessions)
        let read = await SimklSyncEngine(remote: Remote(recorder: Recorder()), mode: .automatic, accountType: "free").readRewatchRuns(stored)
        XCTAssertTrue(read.runs.isEmpty)
    }

    /// A cold start must not blank the row while the plan is still unknown.
    func testAnUnloadedPlanKeepsTheStoredRuns() async {
        var stored = SimklSyncSnapshot(isInitialized: true, watermark: "v0")
        stored.rewatchSessions = [session([1])]
        stored.rewatchRuns = SimklRewatchRuns.derive(from: stored.rewatchSessions)
        let read = await SimklSyncEngine(remote: Remote(recorder: Recorder()), mode: .automatic, accountType: nil).readRewatchRuns(stored)
        XCTAssertEqual(read.runs, stored.rewatchRuns)
    }

    func testAFailedReadKeepsTheRunsAndForcesAWholeReadNextTime() async {
        var stored = SimklSyncSnapshot(isInitialized: true, watermark: "v0", rewatchSessionsComplete: true)
        stored.rewatchSessions = [session([1])]
        stored.rewatchRuns = SimklRewatchRuns.derive(from: stored.rewatchSessions)
        let read = await SimklSyncEngine(remote: Remote(recorder: Recorder(), failsSessions: true), mode: .automatic, accountType: "pro").readRewatchRuns(stored)
        XCTAssertEqual(read.runs, stored.rewatchRuns)
        XCTAssertFalse(read.complete)
    }

    func testAWholeSetTakesTheDeltaOnTheNextChangedSync() async throws {
        let recorder = Recorder()
        let stored = SimklSyncSnapshot(isInitialized: true, watermark: "v0", rewatchSessionsComplete: true)
        _ = try await SimklSyncEngine(remote: Remote(recorder: recorder, watermark: "v1"), mode: .automatic, accountType: "pro").synchronize(stored)
        let calls = await recorder.calls
        XCTAssertTrue(calls.contains("sessions:v0"))
    }

    /// The first sync after the mode was turned on completes the sessions without an activity.
    func testSessionsNeverReadAreCompletedWithoutAnActivity() async throws {
        let recorder = Recorder()
        let stored = SimklSyncSnapshot(isInitialized: true, watermark: "v1")
        let next = try await SimklSyncEngine(remote: Remote(recorder: recorder, sessions: [session([1])]), mode: .automatic, accountType: "pro").synchronize(stored)
        XCTAssertTrue(next.rewatchSessionsComplete)
        XCTAssertEqual(next.rewatchRuns.count, 1)
    }

    func testUnchangedActivitiesSpendNoReads() async throws {
        let recorder = Recorder()
        let stored = SimklSyncSnapshot(isInitialized: true, watermark: "v1", rewatchSessionsComplete: true)
        _ = try await SimklSyncEngine(remote: Remote(recorder: recorder), mode: .automatic, accountType: "pro").synchronize(stored)
        let calls = await recorder.calls
        XCTAssertEqual(calls, ["activities"])
    }

    // MARK: Durable budget

    @MainActor
    func testTheDurableCopyIsTrimmedAndMarkedIncomplete() {
        let many = (1...400).map { index -> SimklSyncEntry in
            var entry = session(Array(1...20))
            entry.show = SimklSyncMedia(title: "Show \(index)", ids: ["imdb": "tt\(index)"])
            return entry
        }
        let durable = SimklAccountStore.Durable(
            accountKey: "me", watermark: "v1", rewatchRuns: SimklRewatchRuns.derive(from: many),
            rewatchSessions: many, rewatchSessionsComplete: true
        )
        let fitted = SimklAccountStore.fitting(durable)
        XCTAssertLessThanOrEqual((try? JSONEncoder().encode(fitted).count) ?? .max, SimklAccountStore.durableByteBudget)
        XCTAssertFalse(fitted.rewatchSessionsComplete)
        XCTAssertLessThan(fitted.rewatchSessions.count, many.count)
    }
}
