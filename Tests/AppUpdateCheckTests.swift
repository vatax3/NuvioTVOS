import XCTest
@testable import Nuvio

/// Whether a newer build exists, decided from the sideloading feed.
final class AppUpdateCheckTests: XCTestCase {
    private func feed(_ versions: [(String, String)]) -> Data {
        let entries = versions.map {
            """
            {"version": "\($0.0)", "buildVersion": "1", "date": "2026-08-26",
             "localizedDescription": "\($0.1)",
             "downloadURL": "https://github.com/vatax3/NuvioTVOS/releases/download/v\($0.0)/Nuvio-\($0.0)-tvOS-unsigned.ipa",
             "size": 1}
            """
        }.joined(separator: ",")
        return Data(#"{"apps": [{"versions": [\#(entries)]}]}"#.utf8)
    }

    // MARK: Comparing versions

    /// The reason this is not a string compare. Lexically "1.0.9" sorts *after* "1.0.23", which
    /// would announce an update backwards for nine releases out of every ten.
    func testDoubleDigitPatchesCompareAsNumbers() {
        XCTAssertTrue(AppUpdateCheck.isNewer("1.0.23", than: "1.0.9"))
        XCTAssertFalse(AppUpdateCheck.isNewer("1.0.9", than: "1.0.23"))
    }

    func testTheSameVersionIsNotAnUpdate() {
        XCTAssertFalse(AppUpdateCheck.isNewer("1.0.23", than: "1.0.23"))
    }

    func testEveryComponentCounts() {
        XCTAssertTrue(AppUpdateCheck.isNewer("1.1.0", than: "1.0.99"))
        XCTAssertTrue(AppUpdateCheck.isNewer("2.0.0", than: "1.99.99"))
        XCTAssertFalse(AppUpdateCheck.isNewer("1.0.99", than: "1.1.0"))
    }

    /// A running build ahead of the feed is a development build, not an update.
    func testABuildAheadOfTheFeedIsNotOfferedAnUpdate() {
        XCTAssertFalse(AppUpdateCheck.isNewer("1.0.23", than: "1.0.24"))
    }

    func testShortAndLongFormsOfTheSameVersionAreEqual() {
        XCTAssertFalse(AppUpdateCheck.isNewer("1.1", than: "1.1.0"))
        XCTAssertFalse(AppUpdateCheck.isNewer("1.1.0", than: "1.1"))
        XCTAssertTrue(AppUpdateCheck.isNewer("1.1.1", than: "1.1"))
    }

    func testGarbageComponentsDoNotAnnounceAnUpdate() {
        XCTAssertFalse(AppUpdateCheck.isNewer("", than: "1.0.23"))
        XCTAssertFalse(AppUpdateCheck.isNewer("nightly", than: "1.0.23"))
    }

    // MARK: Reading the feed

    func testTheNewestEntryIsTheOneOffered() {
        let available = AppUpdateCheck.available(
            in: feed([("1.0.24", "New things"), ("1.0.23", "Older")]), current: "1.0.23"
        )

        XCTAssertEqual(available?.version, "1.0.24")
        XCTAssertEqual(available?.notes, "New things")
        XCTAssertTrue(available?.downloadURL.hasSuffix("Nuvio-1.0.24-tvOS-unsigned.ipa") ?? false)
    }

    func testNothingIsOfferedWhenTheFeedMatches() {
        XCTAssertNil(AppUpdateCheck.available(in: feed([("1.0.23", "")]), current: "1.0.23"))
    }

    /// A feed that fails to parse, is empty, or names a version with no download must produce
    /// silence rather than a card the viewer cannot act on.
    func testAnUnusableFeedOffersNothing() {
        XCTAssertNil(AppUpdateCheck.newest(in: Data("<html>".utf8)))
        XCTAssertNil(AppUpdateCheck.newest(in: Data(#"{"apps": []}"#.utf8)))
        XCTAssertNil(AppUpdateCheck.newest(in: Data(#"{"apps": [{"versions": []}]}"#.utf8)))
        XCTAssertNil(AppUpdateCheck.newest(
            in: Data(#"{"apps": [{"versions": [{"version": "1.0.24", "downloadURL": ""}]}]}"#.utf8)
        ))
    }

    func testTheFeedItReadsIsTheOneAltStoreReads() {
        XCTAssertEqual(
            AppUpdateCheck.feedURL,
            "https://raw.githubusercontent.com/vatax3/NuvioTVOS/main/altstore-source.json"
        )
    }

    // MARK: SemVer & prereleases

    func testPrereleaseVersionsOrderBelowFinalAndCompareNumerically() {
        XCTAssertTrue(AppUpdateCheck.isNewer("1.0.88", than: "1.0.88-beta.10"))
        XCTAssertFalse(AppUpdateCheck.isNewer("1.0.88-beta.10", than: "1.0.88"))
        XCTAssertTrue(AppUpdateCheck.isNewer("1.0.88-beta.10", than: "1.0.88-beta.2"))
        XCTAssertTrue(AppUpdateCheck.isNewer("1.0.88-rc.1", than: "1.0.88-beta.10"))
        XCTAssertTrue(AppUpdateCheck.isNewer("v1.0.88-beta.1", than: "1.0.87"))
    }

    func testUpdateChannelDefaultsFollowRunningVersion() {
        XCTAssertEqual(UpdateChannel.defaultForVersion("1.0.88"), .stable)
        XCTAssertEqual(UpdateChannel.defaultForVersion("1.0.88-beta.1"), .beta)
        XCTAssertEqual(UpdateChannel.fromStoredValue("BETA"), .beta)
        XCTAssertEqual(UpdateChannel.fromStoredValue("stable"), .stable)
        XCTAssertNil(UpdateChannel.fromStoredValue("nightly"))
    }

    func testBannerPolicyRespectsToggleDismissalAndForce() {
        XCTAssertTrue(UpdateBannerPolicy.shouldShow(
            isRemoteNewer: true, force: false, bannerEnabled: true,
            dismissedTag: nil, updateTag: "1.0.88"
        ))
        XCTAssertFalse(UpdateBannerPolicy.shouldShow(
            isRemoteNewer: true, force: false, bannerEnabled: false,
            dismissedTag: nil, updateTag: "1.0.88"
        ))
        XCTAssertFalse(UpdateBannerPolicy.shouldShow(
            isRemoteNewer: true, force: false, bannerEnabled: true,
            dismissedTag: "v1.0.88", updateTag: "1.0.88"
        ))
        XCTAssertTrue(UpdateBannerPolicy.shouldShow(
            isRemoteNewer: true, force: true, bannerEnabled: false,
            dismissedTag: "1.0.88", updateTag: "1.0.88"
        ))
        XCTAssertFalse(UpdateBannerPolicy.shouldShow(
            isRemoteNewer: false, force: true, bannerEnabled: true,
            dismissedTag: nil, updateTag: "1.0.88"
        ))
    }

    // MARK: Channel selection over GitHub Releases

    func testGitHubReleaseSelectorFiltersChannelsDraftsAndAssets() {
        let payload = Data("""
        [
          {
            "tag_name": "v1.0.90-beta.1",
            "name": "1.0.90-beta.1",
            "body": "Draft build",
            "draft": true,
            "prerelease": true,
            "assets": [{"name": "Nuvio-1.0.90-beta.1-tvOS-unsigned.ipa", "browser_download_url": "https://example.com/draft.ipa"}]
          },
          {
            "tag_name": "v1.0.89-beta.2",
            "name": "1.0.89-beta.2",
            "body": "Beta notes",
            "draft": false,
            "prerelease": true,
            "assets": [
              {"name": "checksums.txt", "browser_download_url": "https://example.com/checksums.txt"},
              {"name": "Nuvio-1.0.89-beta.2-tvOS-unsigned.ipa", "browser_download_url": "https://example.com/beta2.ipa"}
            ]
          },
          {
            "tag_name": "v1.0.89-beta.10",
            "name": "1.0.89-beta.10",
            "body": "Missing IPA",
            "draft": false,
            "prerelease": true,
            "assets": [{"name": "notes.txt", "browser_download_url": "https://example.com/notes.txt"}]
          },
          {
            "tag_name": "v1.0.88",
            "name": "1.0.88",
            "body": "Stable notes",
            "draft": false,
            "prerelease": false,
            "assets": [{"name": "Nuvio-1.0.88-tvOS-unsigned.ipa", "browser_download_url": "https://example.com/stable.ipa"}]
          }
        ]
        """.utf8)

        let stable = AppUpdateCheck.available(
            inGitHubReleases: payload, channel: .stable, current: "1.0.87"
        )
        XCTAssertEqual(stable?.version, "1.0.88")
        XCTAssertEqual(stable?.isPrerelease, false)
        XCTAssertEqual(stable?.downloadURL, "https://example.com/stable.ipa")

        let beta = AppUpdateCheck.available(
            inGitHubReleases: payload, channel: .beta, current: "1.0.87"
        )
        XCTAssertEqual(beta?.version, "1.0.89-beta.2")
        XCTAssertEqual(beta?.isPrerelease, true)
        XCTAssertEqual(beta?.notes, "Beta notes")
        XCTAssertEqual(beta?.downloadURL, "https://example.com/beta2.ipa")
    }

    func testStableChannelIgnoresPrereleaseEntriesInFeed() {
        let payload = feed([("1.0.89-beta.1", "Beta"), ("1.0.88", "Stable")])
        let stable = AppUpdateCheck.available(in: payload, current: "1.0.87", channel: .stable)
        XCTAssertEqual(stable?.version, "1.0.88")
        XCTAssertEqual(stable?.isPrerelease, false)

        let beta = AppUpdateCheck.available(in: payload, current: "1.0.87", channel: .beta)
        XCTAssertEqual(beta?.version, "1.0.89-beta.1")
        XCTAssertEqual(beta?.isPrerelease, true)
    }

    func testUpdatePreferencesStayDeviceLocalInSettingsBlob() {
        XCTAssertTrue(SettingsBlob.isExcluded(.init(feature: "theme_settings", key: "update_channel")))
        XCTAssertTrue(SettingsBlob.isExcluded(.init(feature: "theme_settings", key: "update_banner_enabled")))
        XCTAssertTrue(SettingsBlob.isExcluded(.init(feature: "theme_settings", key: "ignored_release_tag")))
    }
}
