import XCTest
@testable import Nuvio

final class MediaServerTests: XCTestCase {

    // MARK: - ServerItemRef (`srv1:`)

    func testServerItemRefEncodeAndParseEscapesColonsAndPercents() {
        let ref = ServerItemRef(connectionId: "conn-1", itemId: "item:100%:abc")
        let encoded = ref.encode()
        XCTAssertEqual(encoded, "srv1:conn-1:item%3A100%25%3Aabc")
        XCTAssertTrue(ServerItemRef.isServerId(encoded))
        XCTAssertEqual(ServerItemRef.parse(encoded), ref)

        XCTAssertNil(ServerItemRef.parse("srv1:conn-1:unescaped:colon"))
        XCTAssertNil(ServerItemRef.parse("tt0111161"))
        XCTAssertNil(ServerItemRef.parse("srv1::item"))
    }

    // MARK: - ServerMediaFacts

    func testServerMediaFactsResolutionAndCodecParsing() {
        // 3840x1600 letterboxed 4K -> 2160; 1920x800 letterboxed 1080p -> 1080
        XCTAssertEqual(ServerMediaFacts.lines(width: 3840, height: 1600), 2160)
        XCTAssertEqual(ServerMediaFacts.lines(width: 1920, height: 800), 1080)
        XCTAssertEqual(ServerMediaFacts.lines(label: "4K"), 2160)
        XCTAssertEqual(ServerMediaFacts.lines(label: "1080p"), 1080)
        XCTAssertEqual(ServerMediaFacts.lines(label: "SD"), 480)

        XCTAssertEqual(ServerMediaFacts.codecLabel("h265"), "HEVC")
        XCTAssertEqual(ServerMediaFacts.codecLabel("x264"), "AVC")
        XCTAssertEqual(ServerMediaFacts.codecLabel("av1"), "AV1")

        XCTAssertEqual(
            ServerMediaFacts.withoutTitle(display: "Commentary with Stan Lee - English - AC3", title: "Commentary with Stan Lee"),
            "English - AC3"
        )
    }

    // MARK: - Address normalization

    func testNormalizeMediaServerAddress() {
        XCTAssertEqual(normalizeMediaServerAddress("192.168.1.10:8096/web/index.html"), "http://192.168.1.10:8096")
        XCTAssertEqual(normalizeMediaServerAddress("https://tv.example.com/emby/", apiPath: "/emby"), "https://tv.example.com")
        XCTAssertNil(normalizeMediaServerAddress("http://user:pass@192.168.1.10:8096"))
        XCTAssertNil(normalizeMediaServerAddress("   "))
    }

    // MARK: - SyncedServer merge & JSON wire shape

    func testSyncedServerMergeAndWireKeys() throws {
        let local = SyncedServer(
            id: "local-id",
            providerId: "jellyfin",
            name: "Home",
            address: "http://10.0.0.2:8096",
            remoteServerId: "srv-1",
            remoteUserId: "usr-1",
            userName: "alice",
            token: "tok-old",
            libraries: [SyncedLibrary(id: "lib1", name: "Movies", kind: "movie", selected: true)],
            enabled: true,
            useCatalogMetadata: false,
            importWatchState: true
        )
        let remote = SyncedServer(
            id: "remote-id",
            providerId: "jellyfin",
            name: "Home Updated",
            address: "http://10.0.0.2:8096",
            remoteServerId: "srv-1",
            remoteUserId: "usr-1",
            userName: "alice",
            token: "tok-new",
            libraries: [SyncedLibrary(id: "lib1", name: "Movies", kind: "movie", selected: true)],
            enabled: true,
            useCatalogMetadata: true,
            importWatchState: nil
        )
        let merged = MediaServerSync.merge(local: [local], remote: [remote], syncedKeys: [local.key])
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].id, "local-id")
        XCTAssertEqual(merged[0].name, "Home Updated")
        XCTAssertEqual(merged[0].token, "tok-new")
        XCTAssertEqual(merged[0].importWatchState, true)

        let data = try JSONEncoder().encode(merged[0])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["provider_id"] as? String, "jellyfin")
        XCTAssertEqual(json["remote_server_id"] as? String, "srv-1")
        XCTAssertEqual(json["remote_user_id"] as? String, "usr-1")
        XCTAssertEqual(json["user_name"] as? String, "alice")
        XCTAssertEqual(json["use_catalog_metadata"] as? Bool, true)
        XCTAssertEqual(json["import_watch_state"] as? Bool, true)
    }

    // MARK: - Provider headers

    func testMediaBrowserAndPlexHeaders() {
        let jf = MediaBrowserProvider(flavor: .jellyfin, appVersion: "1.0.82")
        XCTAssertEqual(jf.authHeaderName, "Authorization")
        XCTAssertTrue(jf.authorizationHeaderValue(token: "abc").contains("Token=\"abc\""))

        let emby = MediaBrowserProvider(flavor: .emby, appVersion: "1.0.82")
        XCTAssertEqual(emby.authHeaderName, "X-Emby-Authorization")
        XCTAssertEqual(emby.apiPath, "/emby")

        let plex = PlexProvider(appVersion: "1.0.82")
        let headers = plex.plexHeaders(token: "px-tok")
        XCTAssertEqual(headers["X-Plex-Product"], "Nuvio")
        XCTAssertEqual(headers["X-Plex-Token"], "px-tok")
    }

    func testSyncedServerDeletionWinsWhenPreviouslySynced() {
        let existing = SyncedServer(
            id: "id-1", providerId: "jellyfin", name: "Home", address: "http://10.0.0.2:8096",
            remoteServerId: "srv-1", remoteUserId: "usr-1", userName: "alice", token: "tok"
        )
        let added = SyncedServer(
            id: "id-2", providerId: "plex", name: "Plex", address: "https://plex.example.com",
            remoteServerId: "srv-2", remoteUserId: "usr-2", userName: "bob", token: "tok2"
        )
        // `existing` was previously synced and removed on the remote side -> dropped; `added` was never synced -> kept.
        let merged = MediaServerSync.merge(
            local: [existing, added],
            remote: [],
            syncedKeys: [existing.key]
        )
        XCTAssertEqual(merged.map(\.id), ["id-2"])
    }

    func testSiloCredentialWireShapeAndCodeFormatting() throws {
        let cred = SiloCredential(
            access: "acc", refresh: "ref", issuedAtMs: 1000, accessExpiresAtMs: 5000,
            profileId: "prof-1", profileToken: "ptok", signInId: "sid-1", syncedAtMs: 1000
        )
        let data = try JSONEncoder().encode(cred)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["profile_id"] as? String, "prof-1")
        XCTAssertEqual(json["profile_token"] as? String, "ptok")
        XCTAssertEqual(json["sign_in_id"] as? String, "sid-1")
        XCTAssertEqual(json["expires_at_ms"] as? Int64, 5000)

        let code = SiloCode(
            deviceCode: "dev", userCode: "12345678", link: "https://silo.local/link",
            linkWithCode: "https://silo.local/link?code=12345678",
            expiresAt: Date().addingTimeInterval(300), pollEverySeconds: 3
        )
        XCTAssertEqual(code.shownCode, "1234 5678")

        let silo = SiloProvider(appVersion: "1.0.84")
        let startBody = silo.buildStartBody(installationId: "inst-1", fileId: "f-1", profileId: "prof-1", legacyQuality: false)
        XCTAssertEqual(startBody["protocol_version"] as? Int, 3)
        XCTAssertEqual(startBody["quality_preference"] as? String, "auto")
    }

    func testPlexHomeUsersParsingAndSwitchWireShape() throws {
        let owner = PlexAccountInfo(token: "owner-tok", id: "1", uuid: "uuid-owner", name: "Alice")
        let homeJSON = Data("""
        {
          "users": [
            {"id": 1, "uuid": "uuid-owner", "title": "Alice", "username": "alice", "admin": true, "restricted": false, "protected": true},
            {"id": 2, "uuid": "uuid-kid", "title": "Kids", "username": null, "admin": false, "restricted": true, "protected": false},
            {"id": 3, "uuid": "", "title": "Ignored"}
          ]
        }
        """.utf8)

        let users = PlexAccountClient.parseHomeUsers(data: homeJSON, fallbackAccount: owner)
        XCTAssertEqual(users.count, 2)
        XCTAssertEqual(users[0].name, "Alice")
        XCTAssertTrue(users[0].admin)
        XCTAssertTrue(users[0].hasPin)
        XCTAssertEqual(users[1].name, "Kids")
        XCTAssertTrue(users[1].restricted)
        XCTAssertFalse(users[1].hasPin)

        // Empty list falls back to the signed-in owner so single-user accounts skip the picker.
        let fallback = PlexAccountClient.parseHomeUsers(data: Data(#"{"users": []}"#.utf8), fallbackAccount: owner)
        XCTAssertEqual(fallback.count, 1)
        XCTAssertEqual(fallback[0].uuid, "uuid-owner")
        XCTAssertFalse(fallback[0].hasPin)

        let switchJSON = Data(#"{"id": 2, "uuid": "uuid-kid", "authToken": "kid-token"}"#.utf8)
        let switched = try PlexAccountClient.parseSwitchedAccount(data: switchJSON, user: users[1])
        XCTAssertEqual(switched.token, "kid-token")
        XCTAssertEqual(switched.id, "2")
        XCTAssertEqual(switched.uuid, "uuid-kid")
        XCTAssertEqual(switched.name, "Kids")

        XCTAssertEqual(UpstreamSettingsManifest.tag, "1.2.0")
    }
}
