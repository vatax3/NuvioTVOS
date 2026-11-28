import XCTest
@testable import Nuvio

/// Upstream's `SimklRewatchPolicyTest`, `SimklRewatchConsentRepositoryTest` and the answer parsing
/// of `SimklTrackingScrobblerTest` (1.2.0-beta.4).
final class SimklRewatchPolicyTests: XCTestCase {
    func testRewatchBookkeepingIsOffUntilAsked() {
        XCTAssertEqual(SimklRewatchMode(storage: nil), .off)
        XCTAssertEqual(SimklRewatchMode(storage: "semi_automatic"), .semiAutomatic)
        XCTAssertEqual(SimklRewatchMode(storage: "bogus"), .off)
    }

    func testRewatchesNeedAPlanThatAllowsThem() {
        XCTAssertTrue(SimklRewatchPolicy.isPlanEligible(" VIP "))
        XCTAssertTrue(SimklRewatchPolicy.isPlanEligible("pro"))
        XCTAssertFalse(SimklRewatchPolicy.isPlanEligible("free"))
        XCTAssertFalse(SimklRewatchPolicy.isPlanEligible(nil))
        XCTAssertTrue(SimklRewatchPolicy.isModeSelectable(.off, accountType: "free"))
        XCTAssertFalse(SimklRewatchPolicy.isModeSelectable(.automatic, accountType: "free"))
    }

    func testAutomaticWritesOnEveryFinishedStopAndSemiOnlyWhereTheViewerSaidSo() {
        XCTAssertTrue(SimklRewatchPolicy.shouldRecordOnStop(mode: .automatic, accountType: "pro", isStop: true, progress: 95))
        XCTAssertFalse(SimklRewatchPolicy.shouldRecordOnStop(mode: .semiAutomatic, accountType: "pro", isStop: true, progress: 95))
        XCTAssertTrue(SimklRewatchPolicy.shouldRecordOnStop(mode: .semiAutomatic, accountType: "pro", isStop: true, progress: 95, consented: true))
        XCTAssertTrue(SimklRewatchPolicy.shouldRecordOnStop(mode: .semiAutomatic, accountType: "pro", isStop: true, progress: 95, hasRunningSession: true))
        XCTAssertFalse(SimklRewatchPolicy.shouldRecordOnStop(mode: .automatic, accountType: "free", isStop: true, progress: 95))
    }

    func testOnlyAFinishedStopWithASessionCarriesTheFlag() {
        XCTAssertFalse(SimklRewatchPolicy.shouldRecordOnStop(mode: .automatic, accountType: "pro", isStop: false, progress: 95))
        XCTAssertFalse(SimklRewatchPolicy.shouldRecordOnStop(mode: .automatic, accountType: "pro", isStop: true, progress: 70))
        XCTAssertFalse(SimklRewatchPolicy.shouldRecordOnStop(mode: .automatic, accountType: "pro", isStop: true, progress: 95, completionThreshold: 97))
        XCTAssertFalse(SimklRewatchPolicy.shouldRecordOnStop(mode: .automatic, accountType: "pro", isStop: true, progress: 95, hasPlaybackSession: false))
    }

    /// A resume at 82 with a threshold of 87 is still an unfinished viewing; a start at 90 is not.
    func testAResumeBelowTheSimklThresholdKeepsTheViewingThatStarted() {
        XCTAssertTrue(SimklRewatchPolicy.playbackHadSession(hasPlaybackSession: false, startProgress: 82, completionThreshold: 87))
        XCTAssertFalse(SimklRewatchPolicy.playbackHadSession(hasPlaybackSession: false, startProgress: 90, completionThreshold: 87))
        XCTAssertFalse(SimklRewatchPolicy.playbackHadSession(hasPlaybackSession: false, startProgress: nil, completionThreshold: 87))
    }

    func testOnlySemiAutomaticAsksAndOnlyBeforeAPlaybackThatOpensARun() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let old = SimklRewatchPolicy.PriorWatch(wasWatched: true, watchedAt: now.addingTimeInterval(-3 * 86_400))
        let recent = SimklRewatchPolicy.PriorWatch(wasWatched: true, watchedAt: now.addingTimeInterval(-3_600))
        XCTAssertTrue(SimklRewatchPolicy.shouldAsk(mode: .semiAutomatic, accountType: "vip", priorWatch: old, now: now))
        XCTAssertFalse(SimklRewatchPolicy.shouldAsk(mode: .automatic, accountType: "vip", priorWatch: old, now: now))
        XCTAssertFalse(SimklRewatchPolicy.shouldAsk(mode: .semiAutomatic, accountType: "vip", priorWatch: recent, now: now))
        XCTAssertFalse(SimklRewatchPolicy.shouldAsk(mode: .semiAutomatic, accountType: "vip", priorWatch: .none, now: now))
        XCTAssertFalse(SimklRewatchPolicy.shouldAsk(mode: .semiAutomatic, accountType: "vip", priorWatch: old, now: now, progress: 85))
        XCTAssertTrue(SimklRewatchPolicy.shouldAsk(mode: .semiAutomatic, accountType: "vip", priorWatch: .init(wasWatched: true, watchedAt: nil), now: now))
    }

    func testAManualMarkIsARewatchOnlyWhereTheAccountCanTakeOne() {
        XCTAssertTrue(SimklRewatchPolicy.shouldRecordOnMark(mode: .automatic, accountType: "pro", isRepeatViewing: true))
        XCTAssertTrue(SimklRewatchPolicy.shouldRecordOnMark(mode: .semiAutomatic, accountType: "pro", isRepeatViewing: false, explicitRewatch: true))
        XCTAssertFalse(SimklRewatchPolicy.shouldRecordOnMark(mode: .automatic, accountType: "pro", isRepeatViewing: false))
        XCTAssertFalse(SimklRewatchPolicy.shouldRecordOnMark(mode: .off, accountType: "pro", isRepeatViewing: true))
    }

    func testOnlyARewatchWithAnAddedEpisodeIsRecorded() {
        XCTAssertTrue(SimklRewatchPolicy.historyRewatchWasRecorded(status: "active", addedCount: 1))
        XCTAssertFalse(SimklRewatchPolicy.historyRewatchWasRecorded(status: "active", addedCount: 0))
        XCTAssertFalse(SimklRewatchPolicy.historyRewatchWasRecorded(status: "first_watch", addedCount: 1))
    }

    func testStatusesAreReadFromTheWire() {
        XCTAssertEqual(SimklRewatchStatus.fromWire(" ACTIVE "), .active)
        XCTAssertEqual(SimklRewatchStatus.fromWire("too_soon"), .tooSoon)
        XCTAssertEqual(SimklRewatchStatus.fromWire("pro_required"), .proRequired)
        XCTAssertEqual(SimklRewatchStatus.fromWire("something_new"), .unknown)
        XCTAssertNil(SimklRewatchStatus.fromWire(""))
    }

    // MARK: Scrobble answers

    func testAStopAnswerCarriesTheRewatchSession() throws {
        let body = Data(#"{"id":42,"action":"scrobble","progress":95,"rewatch_id":991,"rewatch_status":"active"}"#.utf8)
        let result = try XCTUnwrap(SimklClient.scrobbleResult(status: 201, data: body, action: .stop, progress: 95, threshold: 80))
        XCTAssertEqual(result.outcome, .scrobble)
        XCTAssertEqual(result.playbackId, 42)
        XCTAssertEqual(result.rewatchId, 991)
        XCTAssertEqual(result.rewatchStatus, .active)
    }

    /// Without an `action`, the threshold the stop was sent with decides.
    func testAStopWithoutAnActionIsReadAgainstItsThreshold() throws {
        let body = Data(#"{"id":7,"progress":85}"#.utf8)
        XCTAssertEqual(SimklClient.scrobbleResult(status: 200, data: body, action: .stop, progress: 85, threshold: 87)?.outcome, .pause)
        XCTAssertEqual(SimklClient.scrobbleResult(status: 200, data: body, action: .stop, progress: 85, threshold: 80)?.outcome, .scrobble)
    }

    func testAConflictOnAStopIsAWatchTheAccountAlreadyCounted() {
        let body = Data(#"{"watched_at":"2026-08-01T20:00:00Z"}"#.utf8)
        XCTAssertEqual(SimklClient.scrobbleResult(status: 409, data: body, action: .stop, progress: 95, threshold: 80)?.outcome, .scrobble)
        XCTAssertNil(SimklClient.scrobbleResult(status: 409, data: body, action: .start, progress: 10, threshold: 80))
        XCTAssertNil(SimklClient.scrobbleResult(status: 500, data: Data(), action: .stop, progress: 95, threshold: 80))
    }

    // MARK: Prior watch

    private let dark = SimklSyncMedia(title: "Dark", year: 2017, ids: ["imdb": "tt5753856"])

    private func library(_ episodes: [SimklSyncEpisode], nextToWatch: String? = nil) -> [SimklSyncEntry] {
        var entry = SimklSyncEntry(mediaType: .shows, lastWatchedAt: "2026-03-01T20:00:00Z", show: dark, seasons: [SimklSyncSeason(number: 1, episodes: episodes)])
        entry.nextToWatch = nextToWatch
        return [entry]
    }

    func testAWatchedEpisodeIsAPriorWatchWithItsDate() {
        let entries = library([SimklSyncEpisode(number: 2, watchedAt: "2026-03-01T20:00:00Z")])
        let prior = SimklPriorWatch.forPlayback(.init(media: dark, isMovie: false, season: 1, episode: 2), in: entries)
        XCTAssertTrue(prior.wasWatched)
        XCTAssertEqual(prior.watchedAt, SimklTime.parse("2026-03-01T20:00:00Z"))
        XCTAssertFalse(SimklPriorWatch.forPlayback(.init(media: dark, isMovie: false, season: 1, episode: 3), in: entries).wasWatched)
    }

    /// The account sometimes answers with summary markers and no episode rows.
    func testWithoutEpisodeRowsTheSummaryDecidesForAMark() {
        let entries = library([], nextToWatch: "S01E05")
        XCTAssertTrue(SimklPriorWatch.forMark(.init(media: dark, isMovie: false, season: 1, episode: 4), in: entries).wasWatched)
        XCTAssertFalse(SimklPriorWatch.forMark(.init(media: dark, isMovie: false, season: 1, episode: 5), in: entries).wasWatched)
        XCTAssertFalse(SimklPriorWatch.forPlayback(.init(media: dark, isMovie: false, season: 1, episode: 4), in: entries).wasWatched)
    }

    func testSummaryMarkers() {
        XCTAssertEqual(SimklPriorWatch.summaryEpisode("S02E07").map { [$0.season ?? -1, $0.episode] }, [2, 7])
        XCTAssertEqual(SimklPriorWatch.summaryEpisode("e7").map { [$0.season ?? -1, $0.episode] }, [-1, 7])
        XCTAssertNil(SimklPriorWatch.summaryEpisode("S02"))
    }
}

/// Upstream's `SimklRewatchConsentRepositoryTest`.
@MainActor
final class SimklRewatchConsentTests: XCTestCase {
    private func question(_ key: String) -> SimklRewatchConsent.Question { .init(seriesKey: key, title: key) }

    func testNoQuestionIsOpenUntilOneIsAsked() {
        XCTAssertNil(SimklRewatchConsent().question)
    }

    func testAskingBeforeAPlaybackWaitsForAnAnswer() async {
        let consent = SimklRewatchConsent()
        let waiting = Task { await consent.askAndAwait(self.question("dark")) }
        await Task.yield()
        XCTAssertEqual(consent.question?.seriesKey, "dark")
        consent.markShown()
        consent.grant()
        await waiting.value
        XCTAssertTrue(consent.isGranted("dark"))
    }

    /// A question that never reached the screen cannot hold playback.
    func testAQuestionNeverShownTimesOut() async {
        let consent = SimklRewatchConsent()
        await consent.askAndAwait(question("dark"), timeout: .milliseconds(50))
        XCTAssertNil(consent.question)
        consent.ask(question("dark"))
        XCTAssertNil(consent.question, "the timeout counts as a dismissal for this playback")
    }

    func testADismissedQuestionIsNotAskedAgainUntilThePlaybackEnds() {
        let consent = SimklRewatchConsent()
        consent.ask(question("dark"))
        consent.dismiss()
        consent.ask(question("dark"))
        XCTAssertNil(consent.question)
        consent.clearDismissal("dark")
        consent.ask(question("dark"))
        XCTAssertEqual(consent.question?.seriesKey, "dark")
    }

    func testAYesCoversTheSeriesUntilASessionTakesOver() {
        let consent = SimklRewatchConsent()
        consent.ask(question("dark"))
        consent.grant()
        XCTAssertTrue(consent.isGranted("dark"))
        consent.ask(question("dark"))
        XCTAssertNil(consent.question)
        consent.releaseGrant("dark")
        XCTAssertFalse(consent.isGranted("dark"))
    }

    func testANoKeepsTheSeriesQuietForTheAppRun() {
        let consent = SimklRewatchConsent()
        consent.ask(question("dark"))
        consent.decline()
        consent.ask(question("dark"))
        XCTAssertNil(consent.question)
        XCTAssertFalse(consent.isGranted("dark"))
    }

    func testAnswersForOneSeriesSurviveAnother() {
        let consent = SimklRewatchConsent()
        consent.ask(question("dark")); consent.grant()
        consent.ask(question("lost")); consent.grant()
        XCTAssertTrue(consent.isGranted("dark"))
        XCTAssertTrue(consent.isGranted("lost"))
        consent.ask(question("severance"))
        XCTAssertEqual(consent.question?.seriesKey, "severance")
    }

    func testTheQuestionAlreadyOpenIsNotReplaced() {
        let consent = SimklRewatchConsent()
        consent.ask(question("dark"))
        consent.markShown()
        consent.ask(question("dark"))
        XCTAssertTrue(consent.questionShown)
    }

    /// Sign-out (and, through the per-profile instance, a profile switch) drops every answer.
    func testClearingDropsEveryAnswerAndTheOpenQuestion() {
        let consent = SimklRewatchConsent()
        consent.ask(question("dark")); consent.grant()
        consent.ask(question("lost"))
        consent.clear()
        XCTAssertNil(consent.question)
        XCTAssertFalse(consent.isGranted("dark"))
    }

    func testTheSeriesKeyIgnoresTheEpisode() {
        XCTAssertEqual(
            SimklRewatchConsent.seriesKey(contentType: "series", contentId: "TT5753856"),
            SimklRewatchConsent.seriesKey(contentType: "Series", contentId: "tt5753856 ")
        )
    }
}
