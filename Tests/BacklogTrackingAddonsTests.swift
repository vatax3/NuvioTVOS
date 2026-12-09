import XCTest
@testable import Nuvio

/// Backlog release 1.0.77: Stremio player and library tracking addons, pinned to upstream's
/// `AddonEventDispatcherTest.kt` and `AddonEventDispatcher.kt` at 1.2.0-beta.5.
@MainActor
final class BacklogTrackingAddonsTests: XCTestCase {
    private let player = AddonEvents.playerResource
    private let library = AddonEvents.libraryResource

    private func trackingAddon(
        _ baseUrl: String,
        resources: [String]? = nil,
        idPrefixes: [String] = [],
        enabled: Bool = true
    ) -> Addon {
        Addon(
            id: baseUrl, name: baseUrl, displayName: baseUrl, version: "1.0.0", baseUrl: baseUrl,
            catalogs: [], types: [.movie, .series], rawTypes: ["movie", "series"],
            resources: (resources ?? [player, library]).map {
                AddonResource(name: $0, types: ["movie", "series"], idPrefixes: nil)
            },
            idPrefixes: idPrefixes, enabled: enabled
        )
    }

    // MARK: The wire

    func testTheEventUrlEncodesIdsAndExtrasAndKeepsTheBaseQuery() {
        XCTAssertEqual(
            AddonEvents.eventURL(
                baseUrl: "https://addon.example/token?lang=pl", resource: library, type: "series",
                id: "tt0898266", extra: [("action", "watched"), ("videoId", "tt0898266:1:1,tt0898266:1:2")]
            ),
            "https://addon.example/token/library/series/tt0898266/" +
                "action=watched&videoId=tt0898266%3A1%3A1%2Ctt0898266%3A1%3A2.json?lang=pl"
        )
    }

    func testThePlayerEventUrlEncodesTheVideoId() {
        XCTAssertEqual(
            AddonEvents.eventURL(
                baseUrl: "https://addon.example/", resource: player, type: "series", id: "kitsu:48239:1",
                extra: [("action", "start"), ("currentTime", "0"), ("duration", "1465319")]
            ),
            "https://addon.example/player/series/kitsu%3A48239%3A1/action=start&currentTime=0&duration=1465319.json"
        )
    }

    func testSpacesAreEncodedAsPercentTwentyAndJavasSafeCharactersStay() {
        XCTAssertEqual(AddonEvents.encode("a b*c.d-e_f~"), "a%20b*c.d-e_f%7E")
    }

    func testVideoIdsAreDeduplicatedAndChunkedByAHundred() {
        let ids = (1...250).map { "tt1:1:\($0)" } + ["tt1:1:1", "", " "]
        let chunks = AddonEvents.videoIdChunks(ids)
        XCTAssertEqual(chunks.map(\.count), [100, 100, 50])
        XCTAssertEqual(chunks.first?.first, "tt1:1:1")
        XCTAssertEqual(chunks.last?.last, "tt1:1:250")
    }

    func testAnEpisodeWithoutItsOwnIdIsAddressedBySeasonAndNumber() {
        XCTAssertEqual(AddonEvents.episodeVideoId(contentId: "tt1", videoId: "tt1:2:3", season: 2, episode: 3), "tt1:2:3")
        XCTAssertEqual(AddonEvents.episodeVideoId(contentId: "tt1", videoId: "tt1", season: 2, episode: 3), "tt1:2:3")
        XCTAssertEqual(AddonEvents.episodeVideoId(contentId: "tt1", videoId: nil, season: nil, episode: nil), "tt1:0:0")
    }

    // MARK: Who hears it

    func testEventsGoOnlyToEnabledAddonsDeclaringTheResourceAndMatchingTheId() {
        let addons = [
            trackingAddon("https://all.example"),
            trackingAddon("https://tt-only.example", idPrefixes: ["tt"]),
            trackingAddon("https://disabled.example", enabled: false),
            trackingAddon("https://player-only.example", resources: [player])
        ]
        XCTAssertEqual(
            AddonEvents.recipients(resource: library, type: "series", id: "kitsu:48239", addons: addons).map(\.baseUrl),
            ["https://all.example"]
        )
    }

    func testHasEnabledAddonOnlyCountsEnabledAddonsDeclaringTheResource() {
        let addons = [
            trackingAddon("https://player.example", resources: [player]),
            trackingAddon("https://library-off.example", resources: [library], enabled: false)
        ]
        XCTAssertTrue(AddonEvents.hasEnabledAddon(for: player, in: addons))
        XCTAssertFalse(AddonEvents.hasEnabledAddon(for: library, in: addons))
    }

    func testATrackingAddonDeclaresPlayerOrLibrary() {
        XCTAssertTrue(trackingAddon("https://a.example", resources: [player]).isTrackingAddon)
        XCTAssertTrue(trackingAddon("https://a.example", resources: [library]).isTrackingAddon)
        XCTAssertFalse(trackingAddon("https://a.example", resources: ["stream", "meta"]).isTrackingAddon)
    }

    // MARK: Delivery

    private actor Delivered {
        var urls: [String] = []
        func append(_ url: String) { urls.append(url) }
    }

    private func waitFor(_ condition: @escaping () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out")
    }

    func testEventsForOneAddonKeepTheirOrder() async throws {
        let delivered = Delivered()
        let dispatcher = AddonEventDispatcher { url in await delivered.append(url.absoluteString) }
        let target = AddonPlayerEventTarget(type: "series", videoId: "tt1:1:7")
        for (index, action) in [AddonPlayerAction.start, .pause, .start, .stop].enumerated() {
            dispatcher.player(target, action: action, currentTimeMs: Int64(index) * 1_000, durationMs: 10_000,
                              addons: [trackingAddon("https://addon.example")])
        }
        try await waitFor { await delivered.urls.count == 4 }
        let actions = await delivered.urls.map { $0.components(separatedBy: "action=")[1].components(separatedBy: "&")[0] }
        XCTAssertEqual(actions, ["start", "pause", "start", "stop"])
    }

    func testASlowAddonDoesNotDelayEventsForOtherAddons() async throws {
        let delivered = Delivered()
        let dispatcher = AddonEventDispatcher { url in
            if url.host == "slow.example" { try? await Task.sleep(for: .seconds(30)) }
            await delivered.append(url.absoluteString)
        }
        let addons = [trackingAddon("https://slow.example"), trackingAddon("https://fast.example")]
        let target = AddonPlayerEventTarget(type: "movie", videoId: "tt1254207")
        dispatcher.player(target, action: .start, currentTimeMs: 0, durationMs: 1_000, addons: addons)
        dispatcher.player(target, action: .pause, currentTimeMs: 500, durationMs: 1_000, addons: addons)
        try await waitFor {
            await delivered.urls.contains { $0.hasPrefix("https://fast.example/") && $0.contains("action=pause") }
        }
    }

    // MARK: The player's rule (`emitAddonPlayerEvent`)

    func testThePlayerSendsStartPauseAndOneStop() {
        var state = AddonPlayerEventState()
        let episode = AddonPlayerEventTarget(type: "series", videoId: "tt1:1:1")
        XCTAssertTrue(state.emit(.pause, target: episode).isEmpty, "no pause before a start")
        XCTAssertTrue(state.emit(.stop, target: episode).isEmpty, "no stop before a start")
        XCTAssertEqual(state.emit(.start, target: episode).map(\.action), [.start])
        XCTAssertTrue(state.emit(.start, target: episode).isEmpty, "the same action twice sends once")
        XCTAssertEqual(state.emit(.start, target: episode, resend: true).map(\.action), [.start], "a seek resends")
        XCTAssertEqual(state.emit(.pause, target: episode).map(\.action), [.pause])
        XCTAssertEqual(state.emit(.stop, target: episode).map(\.action), [.stop])
        XCTAssertTrue(state.emit(.stop, target: episode).isEmpty, "stop goes once")
    }

    func testANewVideoStopsTheOldOneFirst() {
        var state = AddonPlayerEventState()
        let first = AddonPlayerEventTarget(type: "series", videoId: "tt1:1:1")
        let second = AddonPlayerEventTarget(type: "series", videoId: "tt1:1:2")
        _ = state.emit(.start, target: first)
        let events = state.emit(.start, target: second)
        XCTAssertEqual(events.map(\.target), [first, second])
        XCTAssertEqual(events.map(\.action), [.stop, .start])
    }

    func testADebridPlaceholderClipIsReportedToNobody() {
        XCTAssertFalse(AddonEvents.isShortPlaceholder(durationMs: 0), "an unknown duration is not a placeholder")
        XCTAssertTrue(AddonEvents.isShortPlaceholder(durationMs: 1))
        XCTAssertTrue(AddonEvents.isShortPlaceholder(durationMs: 120_999))
        XCTAssertFalse(AddonEvents.isShortPlaceholder(durationMs: 121_000))
    }

    // MARK: Consent (`TrackingAddonConsentController`)

    func testInstallAnswersYesAndASecondRequestAnswersTheFirstWithNo() async throws {
        let consent = TrackingAddonConsent()
        let addon = trackingAddon("https://addon.example")
        let first = Task { await consent.request(installUrl: "https://one.example", addon: addon) }
        try await waitFor { await MainActor.run { consent.pending?.installUrl == "https://one.example" } }
        let second = Task { await consent.request(installUrl: "https://two.example", addon: addon) }
        let firstAnswer = await first.value
        XCTAssertFalse(firstAnswer)
        try await waitFor { await MainActor.run { consent.pending?.installUrl == "https://two.example" } }
        consent.install()
        let secondAnswer = await second.value
        XCTAssertTrue(secondAnswer)
        XCTAssertNil(consent.pending)
    }

    func testCancellingAnswersNo() async throws {
        let consent = TrackingAddonConsent()
        let answer = Task { await consent.request(installUrl: "https://one.example", addon: trackingAddon("https://one.example")) }
        try await waitFor { await MainActor.run { consent.pending != nil } }
        consent.dismiss()
        let declined = await answer.value
        XCTAssertFalse(declined)
    }
}
