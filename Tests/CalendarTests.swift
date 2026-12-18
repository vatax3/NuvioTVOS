import XCTest
@testable import Nuvio

/// The episode calendar (upstream 1.2.0-beta.5), from upstream's `CalendarPolicyTest`,
/// `CalendarSnapshotsTest`, `CalendarTargetsTest`, `CalendarPremieresTest`, `CalendarDaysTest`
/// and `CalendarSyncContractTest`.
final class CalendarTests: XCTestCase {
    private let now = Int64(ISO8601DateFormatter().date(from: "2026-11-30T12:00:00Z")!.timeIntervalSince1970 * 1000)
    private let hour: Int64 = 3_600_000
    private var day: Int64 { 24 * hour }

    private func iso(_ ms: Int64) -> String {
        ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    private func episode(_ number: Int, _ released: String, videoId: String? = nil, season: Int = 1) -> CalendarEpisode {
        CalendarEpisode(videoId: videoId ?? "tt1:\(season):\(number)", season: season, episode: number, title: nil, released: released, thumbnail: nil)
    }

    private func aired(_ count: Int) -> [CalendarEpisode] {
        (1...count).map { episode($0, iso(now - Int64(count - $0 + 1) * hour)) }
    }

    private func upcoming(_ count: Int, from: Int) -> [CalendarEpisode] {
        (0..<count).map { episode(from + $0, iso(now + Int64($0 + 1) * hour)) }
    }

    // MARK: Policy

    func testTrimKeepsTheRecentWindowSortedAndDropsOlderEpisodes() {
        let trimmed = CalendarPolicy.trim([
            episode(3, "2026-12-10T02:00:00Z"), episode(1, "2026-09-01T02:00:00Z"),
            episode(2, "2026-11-20T02:00:00Z"), episode(4, "not a date")
        ], nowMs: now)
        XCTAssertEqual(trimmed.map(\.episode), [2, 3])
    }

    func testTrimRemovesDuplicateSeasonAndEpisodeNumbers() {
        let trimmed = CalendarPolicy.trim([
            episode(1, "2026-12-02T02:00:00Z", videoId: "late"), episode(1, "2026-12-01T02:00:00Z", videoId: "early")
        ], nowMs: now)
        XCTAssertEqual(trimmed.map(\.videoId), ["early"])
    }

    func testTrimCapsTheEpisodeCount() {
        let trimmed = CalendarPolicy.trim((1...200).map { episode($0, iso(now + Int64($0) * hour)) }, nowMs: now)
        XCTAssertEqual(trimmed.count, CalendarPolicy.maxEpisodes)
        XCTAssertEqual(trimmed.first?.episode, 1)
    }

    func testTrimJudgesTheWindowEdgeByTheExactInstant() {
        let trimmed = CalendarPolicy.trim([
            episode(1, "2026-09-28T23:00:00Z"), episode(2, "2026-09-29T03:00:00-10:00"), episode(3, "2026-09-27")
        ], nowMs: now)
        XCTAssertEqual(trimmed.map(\.episode), [2])
    }

    func testTrimSplitsTheCapBetweenAiredAndUpcoming() {
        XCTAssertEqual(CalendarPolicy.trim(aired(80) + upcoming(80, from: 81), nowMs: now).map(\.episode), Array(51...110))
        XCTAssertEqual(CalendarPolicy.trim(aired(5) + upcoming(100, from: 6), nowMs: now).map(\.episode), Array(1...60))
        XCTAssertEqual(CalendarPolicy.trim(aired(100) + upcoming(2, from: 101), nowMs: now).map(\.episode), Array(43...102))
    }

    func testRefreshSchedule() {
        let airsAt = now + 2 * day
        XCTAssertEqual(CalendarPolicy.nextRefreshAt([episode(1, iso(airsAt))], nowMs: now), airsAt + CalendarPolicy.afterAirMs)
        XCTAssertEqual(CalendarPolicy.nextRefreshAt([episode(1, "2027-03-01T02:00:00Z")], nowMs: now), now + CalendarPolicy.maxWaitMs)
        XCTAssertEqual(CalendarPolicy.nextRefreshAt([episode(1, iso(now - 3 * day))], nowMs: now), now + CalendarPolicy.airingRecheckMs)
        XCTAssertEqual(CalendarPolicy.nextRefreshAt([episode(1, iso(now - 30 * day))], nowMs: now), now + CalendarPolicy.maxWaitMs)
        XCTAssertEqual(CalendarPolicy.nextRefreshAt([], nowMs: now), now + CalendarPolicy.idleRecheckMs)
        XCTAssertEqual(CalendarPolicy.nextRefreshAt([], nowMs: now, hasOlderEpisodes: true), now + CalendarPolicy.endedRecheckMs)
    }

    func testRetriesBackOffToADay() {
        XCTAssertEqual(CalendarPolicy.retryAt(failures: 1, nowMs: now), now + 30 * 60_000)
        XCTAssertEqual(CalendarPolicy.retryAt(failures: 2, nowMs: now), now + 60 * 60_000)
        XCTAssertEqual(CalendarPolicy.retryAt(failures: 20, nowMs: now), now + day)
    }

    func testReleaseDates() {
        XCTAssertEqual(CalendarRelease.instant("2026-12-03"), ISO8601DateFormatter().date(from: "2026-12-03T00:00:00Z"))
        XCTAssertEqual(CalendarRelease.instant("2026-12-03T02:00:00.000Z"), ISO8601DateFormatter().date(from: "2026-12-03T02:00:00Z"))
        XCTAssertEqual(CalendarRelease.instant("Aired 2026-12-03 on HBO"), ISO8601DateFormatter().date(from: "2026-12-03T00:00:00Z"))
        // A timestamp moves into the viewer's zone; a plain date stays the provider's day.
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(CalendarRelease.localDay("2026-12-03T20:00:00Z", zone: tokyo)?.day, 4)
        XCTAssertEqual(CalendarRelease.localDay("2026-12-03", zone: tokyo)?.day, 3)
    }

    // MARK: Snapshots

    private func target(_ id: String) -> CalendarTarget {
        CalendarTarget(contentId: id, contentType: "series", name: id, poster: nil, background: nil, logo: nil)
    }

    private func series(_ id: String, fetchedAt: Int64) -> CalendarSeries {
        CalendarSeries(contentId: id, contentType: "series", name: id, fetchedAt: fetchedAt, nextRefreshAt: fetchedAt + day)
    }

    func testResultsMarkPendingAndFailuresBackOff() {
        let found = EpisodeSchedule(name: "Show", poster: nil, background: nil, logo: nil, episodes: [episode(1, iso(now + day))])
        var snapshot = CalendarSnapshot().withResults([(target("a"), .found(found)), (target("b"), .failed)], nowMs: now)
        XCTAssertEqual(snapshot.series.map(\.contentId), ["a"])
        XCTAssertEqual(snapshot.pending, ["a"])
        XCTAssertEqual(snapshot.retries["b"]?.failures, 1)
        snapshot = snapshot.withResults([(target("b"), .missing)], nowMs: now)
        XCTAssertNil(snapshot.retries["b"])
        XCTAssertEqual(snapshot.series.first { $0.contentId == "b" }?.nextRefreshAt, now + CalendarPolicy.missingRecheckMs)
    }

    func testARemoteRowWinsOnlyWhenFetchedLaterAndMovesTheCursor() {
        var local = CalendarSnapshot(series: [series("a", fetchedAt: 50), series("b", fetchedAt: 50)], pending: ["a", "b"])
        local = local.withRemote([
            CalendarRemoteSeries(series: series("a", fetchedAt: 60), updatedAt: "2026-11-30T10:00:00.123456+00:00"),
            CalendarRemoteSeries(series: series("b", fetchedAt: 40), updatedAt: "2026-11-29T10:00:00+00:00")
        ])
        XCTAssertEqual(local.series.first { $0.contentId == "a" }?.fetchedAt, 60)
        XCTAssertEqual(local.series.first { $0.contentId == "b" }?.fetchedAt, 50)
        XCTAssertEqual(local.pending, ["b"])
        XCTAssertEqual(local.cursor, "2026-11-30T10:00:00.123456+00:00")
        XCTAssertEqual(CalendarSnapshot.pullSince(local.cursor), "2026-11-30T09:58:00Z")
    }

    func testPruningKeepsUnfollowedSeriesUntilStale() {
        let snapshot = CalendarSnapshot(series: [series("old", fetchedAt: now - 61 * day), series("recent", fetchedAt: now)])
        XCTAssertEqual(snapshot.pruned(trackedIds: [], nowMs: now).series.map(\.contentId), ["recent"])
    }

    // MARK: Targets and premieres

    private func listed(_ id: String, _ status: CalendarTargets.SimklStatus? = nil, at: TimeInterval = 0, year: String? = nil) -> CalendarTargets.LibrarySeries {
        .init(target: target(id), listedAt: Date(timeIntervalSince1970: at), simklStatus: status, releaseInfo: year)
    }

    func testTargetsFollowActivityThenWatchingThenTheRestCompletedLast() {
        let nowDate = Date(timeIntervalSince1970: Double(now) / 1000)
        let targets = CalendarTargets.compute(
            activity: [.init(target: target("recent"), at: nowDate), .init(target: target("ancient"), at: nowDate.addingTimeInterval(-100 * 86_400))],
            library: [listed("done", .completed, at: 9), listed("plain", at: 5), listed("watching", .watching, at: 1),
                      listed("dropped", .dropped, at: 8), listed("plan", .plantowatch, at: 7)],
            now: nowDate
        )
        XCTAssertEqual(targets.map(\.contentId), ["recent", "watching", "plain", "plan", "done"])
    }

    func testTheCapKeepsSeriesWithAnEpisodeComing() {
        let nowDate = Date()
        let library = (0..<5).map { listed("s\($0)", at: TimeInterval(10 - $0)) }
        let targets = CalendarTargets.compute(activity: [], library: library, now: nowDate, upcomingIds: ["s4"], limit: 2)
        XCTAssertEqual(targets.map(\.contentId), ["s0", "s1", "s4"])
    }

    func testPremiereCandidatesAreRecentUnstartedLibrarySeries() {
        let candidates = CalendarTargets.premiereCandidates(
            library: [listed("new", at: 3, year: "2026–"), listed("old", at: 4, year: "2019"),
                      listed("started", at: 5, year: "2026"), listed("held", .hold, at: 6)],
            startedIds: ["started"], currentYear: 2026
        )
        XCTAssertEqual(candidates.map(\.contentId), ["new"])
    }

    /// Seven days since 1.2.0-beta.6 (32ddc0a45); sixty before.
    func testAPremiereIsCheckedUntilSevenDaysAfterItAired() {
        var show = series("a", fetchedAt: now)
        XCTAssertTrue(CalendarPremieres.needsCheck(nil, nowMs: now))
        show.episodes = [episode(1, iso(now - 5 * day))]
        XCTAssertTrue(CalendarPremieres.needsCheck(show, nowMs: now))
        show.episodes = [episode(1, iso(now - 10 * day))]
        XCTAssertFalse(CalendarPremieres.needsCheck(show, nowMs: now))
        show.episodes = [episode(2, iso(now))]
        XCTAssertFalse(CalendarPremieres.needsCheck(show, nowMs: now), "no premiere in the window: not a new series")
    }

    // MARK: Days

    func testDaysGroupInTheViewersZoneAndListARepeatOnce() {
        var show = series("tt1", fetchedAt: now)
        show.name = "Anime"
        show.episodes = [
            episode(1, "2026-12-03T20:00:00Z", videoId: "kitsu:1"), episode(1, "2026-12-03T20:00:00Z", videoId: "tt1:1:1"),
            episode(2, "2026-12-05")
        ]
        let days = CalendarDays.build(
            series: [show], now: Date(), zone: TimeZone(identifier: "Asia/Tokyo")!,
            from: DateComponents(year: 2026, month: 12, day: 1), to: DateComponents(year: 2026, month: 12, day: 31)
        )
        XCTAssertEqual(days.map(\.id), ["2026-12-04", "2026-12-05"])
        XCTAssertEqual(days.first?.items.count, 1)
    }

    func testTheMonthGridIsSixWeeks() {
        let cells = CalendarDays.monthGrid(year: 2026, month: 12, today: DateComponents(year: 2026, month: 12, day: 5), days: [:])
        XCTAssertEqual(cells.count, 42)
        XCTAssertEqual(cells.filter(\.inMonth).count, 31)
        XCTAssertEqual(cells.filter(\.isToday).count, 1)
    }

    // MARK: The sync contract (CalendarSyncContractTest)

    func testThePushPayloadUsesThePushFunctionsColumns() throws {
        let show = CalendarSeries(
            contentId: "tt1", contentType: "series", name: "Show", poster: "p.jpg",
            episodes: [CalendarEpisode(videoId: "tt1:1:2", season: 1, episode: 2, title: nil, released: "2026-12-01T02:00:00Z", thumbnail: "t.jpg")],
            fetchedAt: 10, nextRefreshAt: 20
        )
        let parameters = try CalendarStore.pushParameters([show], profileId: 3)
        let ours = try JSONSerialization.jsonObject(with: JSONEncoder().encode(parameters["p_series"]!)) as? NSArray
        let theirs = try JSONSerialization.jsonObject(with: Data(#"""
            [{"content_id":"tt1","content_type":"series","name":"Show","poster":"p.jpg","episodes":[{"video_id":"tt1:1:2","season":1,"episode":2,"released":"2026-12-01T02:00:00Z","thumbnail":"t.jpg"}],"fetched_at":10,"next_refresh_at":20}]
            """#.utf8)) as? NSArray
        XCTAssertEqual(ours, theirs)
        XCTAssertEqual(parameters["p_profile_id"], .int(3))
    }

    func testPullRowsDecodeFromThePullFunctionsColumns() throws {
        let body = #"""
            [{"content_id":"tt1","content_type":"series","name":"Show","poster":null,"background":"b.jpg","logo":null,
              "episodes":[{"video_id":"tt1:1:2","season":1,"episode":2,"title":"Two","released":"2026-12-01T02:00:00Z"}],
              "fetched_at":10,"next_refresh_at":20,"updated_at":"2026-11-30T10:00:00.123456+00:00"}]
            """#
        let rows = try JSONDecoder().decode([CalendarRemoteSeries].self, from: Data(body.utf8))
        XCTAssertEqual(rows.first?.series.background, "b.jpg")
        XCTAssertEqual(rows.first?.series.episodes.first?.title, "Two")
        XCTAssertEqual(rows.first?.series.nextRefreshAt, 20)
        XCTAssertEqual(rows.first?.updatedAt, "2026-11-30T10:00:00.123456+00:00")
    }
}
