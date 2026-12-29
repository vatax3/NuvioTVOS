import CoreGraphics
import XCTest
@testable import Nuvio

/// Rules ported in the 1.2.0-beta.11 parity pass.
final class Upstream120Beta11Tests: XCTestCase {

    // MARK: - Accept manifests whose behaviorHints is not an object (866933b)

    func testManifestDecodesNonObjectBehaviorHintsAsNil() throws {
        let payloads = [
            #"{"id":"a","name":"A","version":"1.0","behaviorHints":[]}"#,
            #"{"id":"a","name":"A","version":"1.0","behaviorHints":false}"#,
            #"{"id":"a","name":"A","version":"1.0","behaviorHints":"none"}"#,
            #"{"id":"a","name":"A","version":"1.0","behaviorHints":42}"#,
            #"{"id":"a","name":"A","version":"1.0","behaviorHints":null}"#
        ]
        for json in payloads {
            let dto = try JSONDecoder().decode(AddonManifestDTO.self, from: Data(json.utf8))
            XCTAssertEqual(dto.id, "a", json)
            XCTAssertNil(dto.behaviorHints, json)
        }

        let valid = #"{"id":"b","name":"B","version":"1.0","behaviorHints":{"configurable":true,"configurationRequired":false}}"#
        let parsed = try JSONDecoder().decode(AddonManifestDTO.self, from: Data(valid.utf8))
        XCTAssertEqual(parsed.behaviorHints?.configurable, true)
        XCTAssertEqual(parsed.behaviorHints?.configurationRequired, false)
    }

    // MARK: - Translate the trailer type on trailer cards and in the player (40c50a1)

    func testTrailerTypeTranslatesTrailerCaseInsensitively() {
        XCTAssertEqual(TrailerItem.localizedType("Trailer", trailerLabel: "Bande-annonce"), "Bande-annonce")
        XCTAssertEqual(TrailerItem.localizedType("  trailer  ", trailerLabel: "Zwiastun"), "Zwiastun")
        XCTAssertEqual(TrailerItem.localizedType("TRAILER", trailerLabel: "Bande-annonce"), "Bande-annonce")
        XCTAssertEqual(TrailerItem.localizedType("teaser", trailerLabel: "Bande-annonce"), "Teaser")
        XCTAssertNil(TrailerItem.localizedType("   ", trailerLabel: "Bande-annonce"))
        XCTAssertNil(TrailerItem.localizedType(nil, trailerLabel: "Bande-annonce"))
    }

    // MARK: - Look up skip times again after a failed request (46532eb)

    func testAniSkipRetriesAfterTransientFailureAndCachesFoundOr404() async {
        final class Counter: @unchecked Sendable {
            var calls = 0
        }
        let counter = Counter()
        let found = SkipIntroClient.AniSkipResponse(
            found: true,
            results: [.init(interval: .init(startTime: 10, endTime: 100), skipType: "op")]
        )
        let client = SkipIntroClient(fetchAniSkip: { _ in
            counter.calls += 1
            switch counter.calls {
            case 1: throw URLError(.timedOut)
            case 2: throw StremioError.http(503, "aniskip")
            default: return found
            }
        })

        var counts: [Int] = []
        for _ in 0..<4 {
            let result = await client.segments(malId: 1, episode: 1, episodeLength: 1400)
            counts.append(result.count)
        }
        XCTAssertEqual(counts, [0, 0, 1, 1])
        XCTAssertEqual(counter.calls, 3)

        // Confirmed 404 is cached so an episode without skip times is asked for once.
        let notFoundCounter = Counter()
        let notFoundClient = SkipIntroClient(fetchAniSkip: { _ in
            notFoundCounter.calls += 1
            throw StremioError.http(404, "aniskip")
        })
        let first = await notFoundClient.segments(malId: 2, episode: 1, episodeLength: 1400)
        let second = await notFoundClient.segments(malId: 2, episode: 1, episodeLength: 1400)
        XCTAssertTrue(first.isEmpty)
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(notFoundCounter.calls, 1)
    }

    func testAnimeSkipShowLookupRetriesAfterFailure() async {
        final class Counter: @unchecked Sendable {
            var calls = 0
        }
        let counter = Counter()
        let client = SkipIntroClient(postAnimeSkip: { _, _, request in
            counter.calls += 1
            if counter.calls == 1 {
                throw URLError(.networkConnectionLost)
            }
            if request.query.contains("findShowsByExternalId") {
                return SkipIntroClient.AnimeSkipResponse(
                    data: .init(findShowsByExternalId: [.init(id: "show-1")], findEpisodesByShowId: nil)
                )
            }
            return SkipIntroClient.AnimeSkipResponse(
                data: .init(
                    findShowsByExternalId: nil,
                    findEpisodesByShowId: [
                        .init(
                            season: "1", number: "1", baseDuration: 1400,
                            timestamps: [
                                .init(at: 30, type: .init(name: "Intro")),
                                .init(at: 120, type: .init(name: "Canon"))
                            ]
                        )
                    ]
                )
            )
        })

        let first = await client.animeSkipSegments(anilistId: 99, episode: 1, season: nil, episodeLength: 1400, clientId: "cid")
        XCTAssertTrue(first.isEmpty)

        let second = await client.animeSkipSegments(anilistId: 99, episode: 1, season: nil, episodeLength: 1400, clientId: "cid")
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(second.first?.kind, .intro)
    }

    // MARK: - Background modes & Sidebar glass (3d198dc, 4f06e82, 611e638)

    @MainActor
    func testLayoutSettingsStoreSidebarGlassCouplingAndBackgroundModes() {
        let suiteName = "test.upstream.beta11.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = LayoutSettingsStore(defaults: defaults)
        XCTAssertEqual(store.homeBackgroundMode, .normal)
        XCTAssertEqual(store.detailBackgroundMode, .normal)
        // Earlier blur-on default opens as Dark glass.
        XCTAssertEqual(store.modernSidebarGlass, .dark)

        store.modernSidebarGlass = .light
        XCTAssertTrue(store.modernSidebarBlurEnabled)
        XCTAssertEqual(store.modernSidebarGlass, .light)

        // Switching to None flips modern_sidebar_blur_enabled off without erasing the stored glass choice.
        store.modernSidebarGlass = .none
        XCTAssertFalse(store.modernSidebarBlurEnabled)
        XCTAssertEqual(store.modernSidebarGlass, .none)

        // Re-enabling blur restores the stored Light choice.
        store.modernSidebarBlurEnabled = true
        XCTAssertEqual(store.modernSidebarGlass, .light)

        store.homeBackgroundMode = .cinematic
        store.detailBackgroundMode = .dominantColor
        XCTAssertEqual(store.homeBackgroundMode, .cinematic)
        XCTAssertEqual(store.detailBackgroundMode, .dominantColor)

        // Manifest carries all three keys as strings.
        XCTAssertEqual(UpstreamSettingsManifest.keys["layout_settings"]?["home_background_mode"], .string)
        XCTAssertEqual(UpstreamSettingsManifest.keys["layout_settings"]?["detail_background_mode"], .string)
        XCTAssertEqual(UpstreamSettingsManifest.keys["layout_settings"]?["modern_sidebar_glass"], .string)
    }

    func testArtworkDominantColorBlendClampsBrightLuminanceAndExtractsHue() {
        let darkBg = ArtworkDominantColor.RGB(red: 0.05, green: 0.05, blue: 0.07)
        let brightWhite = ArtworkDominantColor.RGB(red: 1.0, green: 1.0, blue: 1.0)
        let blended = ArtworkDominantColor.blendDominant(brightWhite, over: darkBg)

        let linearLum = ArtworkDominantColor.luminance(
            red: ArtworkDominantColor.toLinear(blended.red),
            green: ArtworkDominantColor.toLinear(blended.green),
            blue: ArtworkDominantColor.toLinear(blended.blue)
        )
        XCTAssertLessThanOrEqual(linearLum, ArtworkDominantColor.maxDominantLuminance + 0.0005)

        // Synthetic solid vibrant blue image should extract blue as dominant channel.
        let width = 16
        let height = 16
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = 20      // R
            pixels[i + 1] = 80  // G
            pixels[i + 2] = 220 // B
            pixels[i + 3] = 255 // A
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let ctx = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmapInfo
        )!
        let cgImage = ctx.makeImage()!
        let extracted = ArtworkDominantColor.extract(from: cgImage)
        XCTAssertNotNil(extracted)
        XCTAssertGreaterThan(extracted!.blue, extracted!.red)
        XCTAssertGreaterThan(extracted!.blue, extracted!.green)
    }
}
