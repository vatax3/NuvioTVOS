import XCTest
@testable import Nuvio

final class ParityFeaturesTests: XCTestCase {

    // MARK: - 1. Per-device audio delay (`remember_audio_delay_per_device`)

    @MainActor
    func testAudioDelayRouteStorePersistsPerRouteAndClearsOnZero() {
        let suite = "com.nuvio.tests.audiodelay.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = AudioDelayRouteStore(defaults: defaults)
        let hdmi = AudioOutputRoute.from(portType: "HDMI", uid: "HDMI-1", portName: "Denon AVR", isBluetooth: false)
        let airpods = AudioOutputRoute.from(portType: "BluetoothA2DP", uid: "AA:BB:CC", portName: "AirPods Pro", isBluetooth: true)

        XCTAssertNotEqual(hdmi.key, airpods.key)
        XCTAssertFalse(hdmi.isBluetooth)
        XCTAssertTrue(airpods.isBluetooth)

        store.saveDelayMs(150, for: hdmi.key)
        store.saveDelaySeconds(-0.225, for: airpods.key)

        XCTAssertEqual(store.delayMs(for: hdmi.key), 150)
        XCTAssertEqual(store.delaySeconds(for: hdmi.key), 0.15, accuracy: 0.0001)
        XCTAssertEqual(store.delayMs(for: airpods.key), -225)
        XCTAssertEqual(store.delaySeconds(for: airpods.key), -0.225, accuracy: 0.0001)

        // Setting back to 0 removes the entry (matching upstream AudioDelayRouteDataStore).
        store.saveDelayMs(0, for: hdmi.key)
        XCTAssertNil(store.delayMs(for: hdmi.key))
        XCTAssertEqual(store.delayMs(for: airpods.key), -225)
    }

    // MARK: - 2. Debrid stream template formatting for media server results

    func testDebridStreamFormatterRendersServerCandidateValues() {
        let ref = ServerItemRef(connectionId: "plex-1", itemId: "42")
        let candidate = ServerCandidate(
            target: ServerPlaybackTarget(item: ref, mediaSourceId: "part-1"),
            title: "4K · HEVC · 24.5 GB",
            description: "Original description",
            filename: "Dune.Part.Two.2024.2160p.UHD.BluRay.REMUX.DV.HDR.Atmos.TrueHD.7.1.mkv",
            sizeBytes: 26_306_674_688,
            media: ServerMediaFacts(
                resolution: 2160,
                videoCodec: "HEVC",
                labels: ["HDR10", "Atmos"],
                bitrateKbps: 68_400
            )
        )
        let values = DebridStreamFormatter.values(
            serverCandidate: candidate,
            service: "Plex",
            server: "Living Room",
            source: "Plex · Living Room"
        )
        XCTAssertEqual(values["stream.resolution"], .text("2160p"))
        XCTAssertEqual(values["stream.encode"], .text("HEVC"))
        XCTAssertEqual(values["stream.type"], .text("server"))
        XCTAssertEqual(values["stream.bitrate"], .text("68 Mbps"))
        XCTAssertEqual(values["service.cached"], .flag(true))
        XCTAssertEqual(values["service.shortName"], .text("Plex"))
        XCTAssertEqual(values["service.name"], .text("Living Room"))
        XCTAssertEqual(values["addon.name"], .text("Plex · Living Room"))

        let templates = DebridStreamTemplates(
            name: #"{stream.resolution::=2160p["4K "||""]}{service.shortName} ({stream.type})"#,
            description: #"{stream.encode} · {stream.bitrate} · {stream.size::bytes}"#
        )
        let rendered = DebridStreamFormatter.renderServerCandidate(
            candidate,
            service: "Plex",
            server: "Living Room",
            source: "Plex · Living Room",
            templates: templates
        )
        XCTAssertEqual(rendered.name, "4K Plex (server)")
        XCTAssertEqual(rendered.description, "HEVC · 68 Mbps · 24.5 GB")
    }

    // MARK: - 4. 428/403 User-Agent fallback for addon-supplied browser agents

    func testUserAgentFallbackDetectsBrowserAgentAndRetriesOn428And403() {
        PlaybackUserAgentFallback.clearRememberedHostsForTest()
        defer { PlaybackUserAgentFallback.clearRememberedHostsForTest() }

        let browserHeaders = [
            "user-agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120.0",
            "Referer": "https://example.com/"
        ]
        XCTAssertTrue(PlaybackUserAgentFallback.isBrowserUserAgent(browserHeaders["user-agent"]))
        XCTAssertFalse(PlaybackUserAgentFallback.isBrowserUserAgent("NuvioPlayer/1.0"))
        XCTAssertFalse(PlaybackUserAgentFallback.isBrowserUserAgent(nil))

        // Parses FFmpeg/mpv HTTP error codes from log lines.
        let logs = [
            "[ffmpeg] tcp: Connected",
            "[ffmpeg/demuxer] http: HTTP error 428 Precondition Required",
            "[stream] Failed to open https://cdn.example.net/video.mkv"
        ]
        XCTAssertEqual(PlaybackUserAgentFallback.httpStatusCode(fromLogLines: logs), 428)

        XCTAssertTrue(
            PlaybackUserAgentFallback.shouldRetryWithFallbackUserAgent(
                httpStatus: 428, headers: browserHeaders, alreadyRetried: false
            )
        )
        XCTAssertTrue(
            PlaybackUserAgentFallback.shouldRetryWithFallbackUserAgent(
                httpStatus: 403, headers: browserHeaders, alreadyRetried: false
            )
        )
        XCTAssertFalse(
            PlaybackUserAgentFallback.shouldRetryWithFallbackUserAgent(
                httpStatus: 404, headers: browserHeaders, alreadyRetried: false
            )
        )
        XCTAssertFalse(
            PlaybackUserAgentFallback.shouldRetryWithFallbackUserAgent(
                httpStatus: 428, headers: browserHeaders, alreadyRetried: true
            )
        )

        let replaced = PlaybackUserAgentFallback.withFallbackUserAgent(browserHeaders)
        XCTAssertEqual(replaced["User-Agent"], PlaybackUserAgentFallback.fallbackUserAgent)
        XCTAssertEqual(replaced["Referer"], "https://example.com/")
        XCTAssertNil(replaced["user-agent"])

        // Remembering a host applies fallback proactively; loopback is ignored.
        PlaybackUserAgentFallback.rememberHost(for: "https://cdn.example.net/stream.mp4")
        PlaybackUserAgentFallback.rememberHost(for: "http://127.0.0.1:8080/local.mp4")
        XCTAssertTrue(PlaybackUserAgentFallback.isRememberedHost(for: "https://CDN.EXAMPLE.NET/other.mp4"))
        XCTAssertFalse(PlaybackUserAgentFallback.isRememberedHost(for: "http://127.0.0.1:8080/local.mp4"))

        let resolved = PlaybackUserAgentFallback.resolvePlaybackHeaders(
            for: "https://cdn.example.net/episode2.mkv", headers: browserHeaders
        )
        XCTAssertEqual(resolved["User-Agent"], PlaybackUserAgentFallback.fallbackUserAgent)
    }

    // MARK: - 5. CryptoJS DES & TripleDES

    func testPluginCryptoDESAndTripleDESRoundTrip() async throws {
        let key8 = Data("12345678".utf8)
        let iv8 = Data("abcdefgh".utf8)
        let plain = Data("Hello Nuvio DES & 3DES!".utf8)

        let desEnc = try XCTUnwrap(PluginCrypto.des(encrypting: true, mode: "CBC", key: key8, iv: iv8, input: plain))
        let desDec = try XCTUnwrap(PluginCrypto.des(encrypting: false, mode: "CBC", key: key8, iv: iv8, input: desEnc))
        XCTAssertEqual(desDec, plain)

        let desEcbEnc = try XCTUnwrap(PluginCrypto.des(encrypting: true, mode: "ECB", key: key8, iv: Data(), input: plain))
        let desEcbDec = try XCTUnwrap(PluginCrypto.des(encrypting: false, mode: "ECB", key: key8, iv: Data(), input: desEcbEnc))
        XCTAssertEqual(desEcbDec, plain)

        // 2-key (16-byte) and 3-key (24-byte) TripleDES.
        let key16 = Data("0123456789abcdef".utf8)
        let tdes16Enc = try XCTUnwrap(PluginCrypto.tripleDES(encrypting: true, mode: "CBC", key: key16, iv: iv8, input: plain))
        let tdes16Dec = try XCTUnwrap(PluginCrypto.tripleDES(encrypting: false, mode: "CBC", key: key16, iv: iv8, input: tdes16Enc))
        XCTAssertEqual(tdes16Dec, plain)

        let key24 = Data("0123456789abcdef01234567".utf8)
        let tdes24Enc = try XCTUnwrap(PluginCrypto.tripleDES(encrypting: true, mode: "ECB", key: key24, iv: Data(), input: plain))
        let tdes24Dec = try XCTUnwrap(PluginCrypto.tripleDES(encrypting: false, mode: "ECB", key: key24, iv: Data(), input: tdes24Enc))
        XCTAssertEqual(tdes24Dec, plain)

        // End-to-end JS runtime verification via `CryptoJS.DES` & `CryptoJS.TripleDES`.
        let js = """
        module.exports = {
            getStreams: async function() {
                var desCipher = CryptoJS.DES.encrypt("https://example.com/des.m3u8", "secret-pass").toString();
                var desUrl = CryptoJS.DES.decrypt(desCipher, "secret-pass").toString(CryptoJS.enc.Utf8);
                var tdesCipher = CryptoJS.TripleDES.encrypt("https://example.com/3des.m3u8", "triple-secret").toString();
                var tdesUrl = CryptoJS.TripleDES.decrypt(tdesCipher, "triple-secret").toString(CryptoJS.enc.Utf8);
                return [{ name: "DES", url: desUrl }, { name: "3DES", url: tdesUrl }];
            }
        };
        """
        let results = await PluginRuntime.shared.execute(
            code: js,
            tmdbId: "1",
            mediaType: "movie",
            season: nil,
            episode: nil,
            scraperId: "crypto-test",
            allowingCache: false
        )
        XCTAssertEqual(results.map(\.url), ["https://example.com/des.m3u8", "https://example.com/3des.m3u8"])
    }
}
