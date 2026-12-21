import Foundation

// MARK: - Silo Sign-In & Credential Models (`SiloModels.kt`)

struct SiloServer: Sendable {
    let address: String
    let serverId: String
    let name: String
    let passwordSignIn: Bool
    let codeSignIn: Bool
    let cancelsCodes: Bool
}

struct SiloCode: Sendable {
    let deviceCode: String
    let userCode: String
    let link: String
    let linkWithCode: String
    let expiresAt: Date
    let pollEverySeconds: TimeInterval

    /// Silo's eight-digit codes read best in two groups of four.
    var shownCode: String {
        let digits = userCode.filter(\.isNumber)
        if digits.count == 8 {
            return "\(digits.prefix(4)) \(digits.dropFirst(4))"
        }
        return userCode
    }
}

enum SiloCodeStatus: Sendable {
    case waiting(opened: Bool, pollAfterSeconds: TimeInterval)
    case approved(SiloTokens)
    case ended(reason: String)
}

struct SiloTokens: Sendable {
    let access: String
    let refresh: String
    let issuedAtMs: Int64
    let accessExpiresAtMs: Int64
    let userId: String
    let userName: String
    let passwordChangeNeeded: Bool
}

struct SiloProfile: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let hasPin: Bool
    let isChild: Bool
    let isPrimary: Bool
}

/// Exact wire shape stored in `SyncedServer.token` for `provider_id == "silo"` (`SiloCredential`
/// in `SiloModels.kt`), so Silo connections round-trip with the Android TV app.
struct SiloCredential: Codable, Hashable, Sendable {
    var access: String
    var refresh: String
    var issuedAtMs: Int64
    var accessExpiresAtMs: Int64
    var profileId: String
    var profileToken: String?
    var signInId: String
    var syncedAtMs: Int64

    enum CodingKeys: String, CodingKey {
        case access, refresh
        case issuedAtMs = "issued_at_ms"
        case accessExpiresAtMs = "expires_at_ms"
        case profileId = "profile_id"
        case profileToken = "profile_token"
        case signInId = "sign_in_id"
        case syncedAtMs = "synced_at_ms"
    }
}

// MARK: - Silo Provider (`SiloClient.kt`, `SiloProvider.kt`, `SiloPlayback.kt`)

final class SiloProvider: MediaServerProvider, @unchecked Sendable {
    let appVersion: String

    private let lock = NSLock()
    private var installationIds: [String: String] = [:]
    private var playStates: [String: PlayState] = [:]

    private struct PlayState {
        let installationId: String
        var sequence: Int64 = 0
        let timelineOffsetSeconds: Double
    }

    init(appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0") {
        self.appVersion = appVersion
    }

    var id: String { "silo" }
    var displayName: String { "Silo" }
    var minimumVersion: String { "" }

    // MARK: - Sign-in flow

    func findServer(typed: String) async throws -> SiloServer {
        guard let address = normalizeMediaServerAddress(typed) else {
            throw ServerException(.unreachable, "Invalid Silo server address")
        }
        let infoData = try await execute(method: "GET", baseUrl: address, path: "/api/v2/system/info")
        let infoObj = (try? JSONSerialization.jsonObject(with: infoData)) as? [String: Any]
        guard (infoObj?["api_major"] as? Int) == 2 else {
            throw ServerException(.unsupported, "Not a Silo v2 server")
        }

        let serverId: String = {
            // Identity is fetched asynchronously below.
            ""
        }()
        _ = serverId

        let identityData = try? await execute(method: "GET", baseUrl: address, path: "/api/v2/system/identity")
        let identityObj = identityData.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let resolvedServerId = (identityObj?["server_id"] as? String)?.nilIfBlank ?? address

        let providersData = try await execute(method: "GET", baseUrl: address, path: "/api/v2/auth/providers")
        let providersObj = (try? JSONSerialization.jsonObject(with: providersData)) as? [String: Any] ?? [:]
        let passwordLogin = (providersObj["password_login"] as? Bool) ?? false
        let providerItems = providersObj["items"] as? [[String: Any]] ?? []
        let hasPassword = passwordLogin || providerItems.contains { ($0["mode"] as? String) == "credentials" }

        let brandingData = try? await execute(method: "GET", baseUrl: address, path: "/api/v2/theme/branding")
        let brandingObj = brandingData.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let serverName = (brandingObj?["server_name"] as? String)?.nilIfBlank ?? displayName

        let capData = try? await execute(method: "GET", baseUrl: address, path: "/api/v2/auth/device/capability")
        let capObj = capData.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let codeSignIn = capObj == nil || (capObj?["state"] as? String) == "available"
        let cancelsCodes = (capObj?["cancel"] as? Bool) ?? true

        return SiloServer(
            address: address,
            serverId: resolvedServerId,
            name: serverName,
            passwordSignIn: hasPassword,
            codeSignIn: codeSignIn,
            cancelsCodes: cancelsCodes
        )
    }

    func startCode(server: SiloServer) async throws -> SiloCode {
        let body = try JSONSerialization.data(withJSONObject: [
            "device_name": "Nuvio on Apple TV",
            "device_platform": "tvos"
        ])
        let data = try await execute(method: "POST", baseUrl: server.address, path: "/api/v2/auth/device/start", body: body)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let deviceCode = (obj["device_code"] as? String)?.nilIfBlank,
              let userCode = (obj["user_code"] as? String)?.nilIfBlank else {
            throw ServerException(.failed, "Could not start Silo device code")
        }
        let link = (obj["verification_uri"] as? String)?.nilIfBlank ?? server.address
        let linkWithCode = (obj["verification_uri_complete"] as? String)?.nilIfBlank ?? link
        let expiresIn = max(60, (obj["expires_in"] as? Int) ?? 900)
        let interval = max(2, (obj["interval"] as? Int) ?? 3)
        return SiloCode(
            deviceCode: deviceCode,
            userCode: userCode,
            link: link,
            linkWithCode: linkWithCode,
            expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn)),
            pollEverySeconds: TimeInterval(interval)
        )
    }

    func pollCode(server: SiloServer, code: SiloCode) async throws -> SiloCodeStatus {
        let body = try JSONSerialization.data(withJSONObject: ["device_code": code.deviceCode])
        let data: Data
        do {
            data = try await execute(method: "POST", baseUrl: server.address, path: "/api/v2/auth/device/poll", body: body)
        } catch let err as ServerException where err.failure == .notFound {
            return .ended(reason: "expired")
        }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (obj["status"] as? String)?.lowercased() ?? "pending"
        let pollAfter = max(code.pollEverySeconds, TimeInterval((obj["poll_after"] as? Int) ?? 0))
        switch status {
        case "approved":
            guard let tokensObj = obj["tokens"] as? [String: Any],
                  let tokens = parseTokens(tokensObj) else {
                return .ended(reason: "used")
            }
            return .approved(tokens)
        case "denied", "canceled", "consumed", "expired":
            return .ended(reason: status)
        default:
            return .waiting(opened: (obj["opened"] as? Bool) ?? false, pollAfterSeconds: pollAfter)
        }
    }

    func cancelCode(server: SiloServer, code: SiloCode) async {
        guard server.cancelsCodes,
              let body = try? JSONSerialization.data(withJSONObject: ["device_code": code.deviceCode]) else { return }
        _ = try? await execute(method: "POST", baseUrl: server.address, path: "/api/v2/auth/device/cancel", body: body)
    }

    func passwordSignIn(server: SiloServer, username: String, password: String) async throws -> SiloTokens {
        let body = try JSONSerialization.data(withJSONObject: [
            "username": username.trimmingCharacters(in: .whitespacesAndNewlines),
            "password": password
        ])
        let data = try await execute(method: "POST", baseUrl: server.address, path: "/api/v2/auth/login", body: body)
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tokens = parseTokens(obj) else {
            throw ServerException(.authRequired, "Invalid username or password")
        }
        if tokens.passwordChangeNeeded {
            throw ServerException(.forbidden, "Password change required in Silo web app")
        }
        return tokens
    }

    func profiles(server: SiloServer, tokens: SiloTokens) async throws -> [SiloProfile] {
        let data = try await execute(
            method: "GET",
            baseUrl: server.address,
            path: "/api/v2/profiles",
            headers: ["Authorization": "Bearer \(tokens.access)"]
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let items = obj["items"] as? [[String: Any]] ?? []
        return items.compactMap { row -> SiloProfile? in
            guard let id = (row["id"] as? String)?.nilIfBlank else { return nil }
            return SiloProfile(
                id: id,
                name: (row["name"] as? String)?.nilIfBlank ?? id,
                hasPin: (row["has_pin"] as? Bool) ?? false,
                isChild: (row["is_child"] as? Bool) ?? false,
                isPrimary: (row["is_primary"] as? Bool) ?? false
            )
        }
    }

    func verifyPin(server: SiloServer, tokens: SiloTokens, profile: SiloProfile, pin: String) async throws -> String? {
        guard !pin.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let body = try JSONSerialization.data(withJSONObject: ["pin": pin])
        let data = try await execute(
            method: "POST",
            baseUrl: server.address,
            path: "/api/v2/profiles/\(encodeSegment(profile.id))/verify-pin",
            headers: ["Authorization": "Bearer \(tokens.access)"],
            body: body
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (obj["valid"] as? Bool) == true else { return nil }
        return (obj["profile_token"] as? String)?.nilIfBlank
    }

    func buildSignIn(
        server: SiloServer,
        tokens: SiloTokens,
        profile: SiloProfile,
        profileToken: String?,
        profileCount: Int
    ) throws -> ServerSignIn {
        let cred = SiloCredential(
            access: tokens.access,
            refresh: tokens.refresh,
            issuedAtMs: tokens.issuedAtMs,
            accessExpiresAtMs: tokens.accessExpiresAtMs,
            profileId: profile.id,
            profileToken: profile.hasPin ? profileToken : nil,
            signInId: UUID().uuidString.lowercased(),
            syncedAtMs: tokens.issuedAtMs
        )
        let encodedToken = String(data: try JSONEncoder().encode(cred), encoding: .utf8) ?? ""
        return ServerSignIn(
            address: server.address,
            serverName: server.name,
            serverId: server.serverId,
            userId: "\(tokens.userId)/\(profile.id)",
            userName: profileCount > 1 ? "\(tokens.userName) · \(profile.name)" : tokens.userName,
            token: encodedToken
        )
    }

    // MARK: - MediaServerProvider

    func libraries(session: ServerSession) async throws -> [ServerLibrary] {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/api/v2/user/libraries",
            headers: try authHeaders(session)
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let items = obj["items"] as? [[String: Any]] ?? []
        return items.compactMap { row -> ServerLibrary? in
            guard let id = (row["id"] as? String)?.nilIfBlank else { return nil }
            let name = (row["name"] as? String)?.nilIfBlank ?? id
            let type = (row["type"] as? String)?.lowercased() ?? ""
            let kind: ServerMediaKind
            switch type {
            case "movie", "movies": kind = .movie
            case "series", "show", "shows", "tv": kind = .series
            case "mixed": kind = .mixed
            default: return nil
            }
            return ServerLibrary(id: id, name: name, kind: kind, selected: true)
        }
    }

    func libraryPage(
        session: ServerSession,
        library: ServerLibrary,
        start: Int,
        limit: Int
    ) async throws -> ServerPage<ServerTitle> {
        var query: [String: String] = [
            "library_id": library.id,
            "sort": "-added_at",
            "limit": String(min(max(1, limit), 200)),
            "offset": String(max(0, start)),
            "image_size": "medium"
        ]
        if library.kind == .movie { query["type"] = "movie" }
        else if library.kind == .series { query["type"] = "series" }
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/api/v2/catalog",
            headers: try authHeaders(session),
            query: query
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let items = obj["items"] as? [[String: Any]] ?? []
        let total = obj["total"] as? Int
        return ServerPage(items: items.compactMap { mapTitle($0, session: session) }, totalCount: total)
    }

    func search(
        session: ServerSession,
        kind: ServerMediaKind,
        libraries: [ServerLibrary],
        query searchText: String,
        limit: Int
    ) async throws -> [ServerTitle] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var out: [ServerTitle] = []
        var seen = Set<String>()
        for lib in libraries where lib.holds(kind) {
            var q: [String: String] = [
                "library_id": lib.id,
                "q": trimmed,
                "limit": String(min(max(1, limit), 100)),
                "image_size": "medium"
            ]
            if kind == .movie { q["type"] = "movie" }
            else if kind == .series { q["type"] = "series" }
            let data = try await execute(
                method: "GET",
                baseUrl: session.connection.address,
                path: "/api/v2/catalog",
                headers: try authHeaders(session),
                query: q
            )
            let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
            for row in items {
                if let title = mapTitle(row, session: session), seen.insert(title.preview.id).inserted {
                    out.append(title)
                }
            }
        }
        return Array(out.prefix(limit))
    }

    func details(session: ServerSession, itemId: String) async throws -> ServerItemDetails {
        let headers = try authHeaders(session)
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/api/v2/catalog/items/\(encodeSegment(itemId))",
            headers: headers,
            query: ["image_size": "large"]
        )
        guard let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ServerException(.notFound)
        }
        let typeStr = (row["type"] as? String)?.lowercased() ?? "movie"
        let isSeries = typeStr == "series" || typeStr == "show"
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: itemId)
        let externalIds = extractExternalIds(row)
        let name = (row["title"] as? String)?.nilIfBlank ?? (row["name"] as? String)?.nilIfBlank ?? "Untitled"
        let year = (row["year"] as? Int).map(String.init)
        let runtimeMin = (row["runtime_minutes"] as? Int) ?? (row["duration_seconds"] as? Int).map { $0 / 60 }
        let cast = (row["cast"] as? [[String: Any]] ?? []).compactMap { person -> MetaCastMember? in
            guard let pName = (person["name"] as? String)?.nilIfBlank else { return nil }
            return MetaCastMember(
                name: pName,
                character: (person["character"] as? String)?.nilIfBlank ?? (person["role"] as? String)?.nilIfBlank,
                photo: absoluteURL(session.connection.address, person["profile_url"] as? String ?? person["photo"] as? String),
                tmdbId: person["tmdb_id"] as? Int
            )
        }

        var videos: [Video] = []
        if isSeries {
            if let seasonsData = try? await execute(
                method: "GET",
                baseUrl: session.connection.address,
                path: "/api/v2/catalog/series/\(encodeSegment(itemId))/seasons",
                headers: headers
            ),
               let seasonsObj = (try? JSONSerialization.jsonObject(with: seasonsData)) as? [String: Any],
               let seasons = seasonsObj["items"] as? [[String: Any]] {
                for season in seasons {
                    let sNum = (season["season_number"] as? Int) ?? (season["number"] as? Int) ?? 1
                    guard let epData = try? await execute(
                        method: "GET",
                        baseUrl: session.connection.address,
                        path: "/api/v2/catalog/series/\(encodeSegment(itemId))/seasons/\(sNum)/episodes",
                        headers: headers
                    ),
                          let epObj = (try? JSONSerialization.jsonObject(with: epData)) as? [String: Any],
                          let epRows = epObj["items"] as? [[String: Any]] else { continue }
                    for ep in epRows {
                        guard let epId = (ep["id"] as? String)?.nilIfBlank else { continue }
                        let epRef = ServerItemRef(connectionId: session.connection.id, itemId: epId).encode()
                        let epNum = (ep["episode_number"] as? Int) ?? (ep["number"] as? Int) ?? 0
                        let epTitle = (ep["title"] as? String)?.nilIfBlank ?? (ep["name"] as? String)?.nilIfBlank ?? "Episode \(epNum)"
                        let epRuntime = (ep["runtime_minutes"] as? Int).map { "\($0) min" }
                        videos.append(Video(
                            id: epRef,
                            name: epTitle,
                            title: epTitle,
                            released: ep["air_date"] as? String,
                            thumbnail: absoluteURL(session.connection.address, ep["still_url"] as? String ?? ep["thumbnail"] as? String),
                            season: sNum,
                            episode: epNum,
                            overview: (ep["overview"] as? String)?.nilIfBlank,
                            runtime: epRuntime
                        ))
                    }
                }
            }
        }

        let meta = Meta(
            id: ref.encode(),
            type: isSeries ? .series : .movie,
            rawType: isSeries ? "series" : "movie",
            name: name,
            poster: absoluteURL(session.connection.address, row["poster_url"] as? String),
            background: absoluteURL(session.connection.address, row["backdrop_url"] as? String),
            logo: absoluteURL(session.connection.address, row["logo_url"] as? String),
            description: (row["overview"] as? String)?.nilIfBlank,
            releaseInfo: year,
            imdbRating: (row["rating"] as? Double).map(Float.init),
            genres: row["genres"] as? [String] ?? [],
            runtime: runtimeMin.map { "\($0) min" },
            castMembers: cast,
            videos: videos,
            ageRating: (row["content_rating"] as? String)?.nilIfBlank,
            imdbId: externalIds["imdb"]
        )
        return ServerItemDetails(meta: meta, externalIds: externalIds)
    }

    func candidates(session: ServerSession, itemId: String) async throws -> [ServerCandidate] {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/api/v2/watch/\(encodeSegment(itemId))",
            headers: try authHeaders(session)
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let versions = obj["versions"] as? [[String: Any]] ?? []
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: itemId)
        return versions.compactMap { v -> ServerCandidate? in
            guard let fileId = (v["file_id"] as? String)?.nilIfBlank else { return nil }
            let res = ServerMediaFacts.lines(label: v["resolution"] as? String)
            let codec = ServerMediaFacts.codecLabel(v["codec_video"] as? String)
            let audio = (v["codec_audio"] as? String)?.uppercased()
            let container = (v["container"] as? String)?.uppercased()
            let sizeBytes = (v["file_size"] as? Int64) ?? (v["file_size"] as? Int).map(Int64.init)
            let bitrate = (v["bitrate"] as? Int64) ?? (v["bitrate"] as? Int).map(Int64.init)
            let filename = (v["file_name"] as? String)?.nilIfBlank
            let facts = ServerMediaFacts(resolution: res, videoCodec: codec, labels: audio.map { [$0] } ?? [], bitrateKbps: bitrate)
            let titleParts = [session.connection.name, facts.resolutionLabel, codec].compactMap { $0 }
            var descParts: [String] = []
            if (v["hdr"] as? Bool) == true { descParts.append("HDR") }
            if let audio { descParts.append(audio) }
            if let container { descParts.append(container) }
            if let sizeBytes, sizeBytes > 0 {
                descParts.append(String(format: "%.2f GB", Double(sizeBytes) / 1_073_741_824.0))
            }
            return ServerCandidate(
                target: ServerPlaybackTarget(item: ref, mediaSourceId: fileId),
                title: titleParts.joined(separator: " · "),
                description: descParts.isEmpty ? filename : descParts.joined(separator: " · "),
                filename: filename,
                sizeBytes: sizeBytes,
                media: facts
            )
        }
    }

    func preparePlayback(session: ServerSession, target: ServerPlaybackTarget) async throws -> ServerPlaybackSession {
        let cred = try decodeCredential(session.token)
        let headers = try authHeaders(session)
        let installId = try await installationId(session: session, headers: headers)

        let fileId: String
        if let explicit = target.mediaSourceId?.nilIfBlank {
            fileId = explicit
        } else {
            let candidates = try await self.candidates(session: session, itemId: target.item.itemId)
            guard let first = candidates.first?.target.mediaSourceId else {
                throw ServerException(.notFound, "No playable Silo version")
            }
            fileId = first
        }

        let startPayload = buildStartBody(
            installationId: installId,
            fileId: fileId,
            profileId: cred.profileId,
            legacyQuality: false
        )
        let decisionData: Data
        do {
            decisionData = try await execute(
                method: "POST",
                baseUrl: session.connection.address,
                path: "/api/v2/playback/start",
                headers: headers,
                body: try JSONSerialization.data(withJSONObject: startPayload)
            )
        } catch let err as ServerException where err.detail?.contains("422") == true {
            let legacyPayload = buildStartBody(
                installationId: installId,
                fileId: fileId,
                profileId: cred.profileId,
                legacyQuality: true
            )
            decisionData = try await execute(
                method: "POST",
                baseUrl: session.connection.address,
                path: "/api/v2/playback/start",
                headers: headers,
                body: try JSONSerialization.data(withJSONObject: legacyPayload)
            )
        }

        let decision = (try? JSONSerialization.jsonObject(with: decisionData)) as? [String: Any] ?? [:]
        guard (decision["outcome"] as? String) == "playable",
              let sessionId = (decision["session_id"] as? String)?.nilIfBlank,
              let plan = decision["playback_plan"] as? [String: Any],
              let stream = plan["stream"] as? [String: Any],
              let rawURL = (stream["url"] as? String)?.nilIfBlank,
              let streamURL = absoluteURL(session.connection.address, rawURL) else {
            let reason = (decision["terminal"] as? [String: Any])?["reason"] as? String
            throw ServerException(.unsupported, reason ?? "Silo playback unavailable")
        }

        let delivery = (plan["delivery"] as? String) ?? ""
        let method: ServerPlayMethod = delivery == "original_http" ? .directPlay : (delivery.hasPrefix("server_remux") ? .directStream : .transcode)
        let offset = ((plan["timeline"] as? [String: Any])?["timeline_offset_seconds"] as? Double) ?? 0.0
        let durationSec = ((plan["source"] as? [String: Any])?["duration_seconds"] as? Double)

        let subInventory = ((plan["subtitle"] as? [String: Any])?["inventory"] as? [[String: Any]]) ?? []
        let subtitles: [Subtitle] = subInventory.compactMap { entry in
            guard (entry["delivery"] as? String) == "sidecar",
                  let subPath = (entry["url"] as? String)?.nilIfBlank,
                  let subURL = absoluteURL(session.connection.address, subPath) else { return nil }
            if method == .directPlay, (entry["source"] as? String) == "embedded" { return nil }
            let trackId = (entry["track_id"] as? String)?.nilIfBlank ?? subPath
            let lang = (entry["language"] as? String)?.nilIfBlank ?? "und"
            let label = (entry["label"] as? String)?.nilIfBlank ?? displayName
            return Subtitle(id: "silo:\(trackId)", url: subURL, lang: lang, addonName: label)
        }

        lock.withLock {
            playStates[sessionId] = PlayState(installationId: installId, sequence: 0, timelineOffsetSeconds: offset)
        }

        return ServerPlaybackSession(
            target: ServerPlaybackTarget(item: target.item, mediaSourceId: fileId),
            mediaSourceId: fileId,
            url: streamURL,
            headers: headers,
            subtitles: subtitles,
            playSessionId: sessionId,
            playMethod: method,
            durationMs: durationSec.map { Int64($0 * 1000) }
        )
    }

    func report(session: ServerSession, playback: ServerPlaybackSession, event: ServerPlaybackEvent) async {
        guard let sessionId = playback.playSessionId, event.type != .start else { return }
        let stateInfo: (String, Int64, Double)? = lock.withLock {
            guard var state = playStates[sessionId] else { return nil }
            state.sequence += 1
            playStates[sessionId] = state
            return (state.installationId, state.sequence, state.timelineOffsetSeconds)
        }
        guard let (installId, seq, offset) = stateInfo,
              let headers = try? authHeaders(session) else { return }
        let positionSec = Double(max(0, event.positionMs)) / 1000.0 + offset
        let path = "/api/v2/playback/\(encodeSegment(sessionId))"

        if event.type == .stop {
            let body = try? JSONSerialization.data(withJSONObject: [
                "installation_id": installId,
                "protocol_version": 3,
                "stop_idempotency_key": UUID().uuidString.lowercased(),
                "sequence": seq,
                "position_seconds": positionSec
            ])
            _ = try? await execute(method: "DELETE", baseUrl: session.connection.address, path: path, headers: headers, body: body)
            _ = lock.withLock { playStates.removeValue(forKey: sessionId) }
        } else {
            let body = try? JSONSerialization.data(withJSONObject: [
                "installation_id": installId,
                "protocol_version": 3,
                "sequence": seq,
                "position_seconds": positionSec,
                "paused": event.isPaused
            ])
            _ = try? await execute(method: "POST", baseUrl: session.connection.address, path: "\(path)/progress", headers: headers, body: body)
        }
    }

    func setPlayed(session: ServerSession, itemId: String, played: Bool) async throws {
        _ = try await execute(
            method: played ? "POST" : "DELETE",
            baseUrl: session.connection.address,
            path: "/api/v2/watched/\(encodeSegment(itemId))",
            headers: try authHeaders(session)
        )
    }

    func lookupTitle(
        session: ServerSession,
        library: ServerLibrary,
        query titleQuery: ServerTitleQuery
    ) async throws -> [ServerIndexEntry] {
        guard let name = titleQuery.name?.nilIfBlank else { return [] }
        var q: [String: String] = ["library_id": library.id, "q": name, "limit": "10"]
        if library.kind == .movie { q["type"] = "movie" }
        else if library.kind == .series { q["type"] = "series" }
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/api/v2/catalog",
            headers: try authHeaders(session),
            query: q
        )
        let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.compactMap { row -> ServerIndexEntry? in
            guard let id = (row["id"] as? String)?.nilIfBlank else { return nil }
            return ServerIndexEntry(
                itemId: id,
                ids: extractExternalIds(row),
                year: row["year"] as? Int,
                title: (row["title"] as? String) ?? (row["name"] as? String)
            )
        }
    }

    func findEpisode(session: ServerSession, seriesItemId: String, season: Int, episode: Int) async throws -> String? {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/api/v2/catalog/series/\(encodeSegment(seriesItemId))/seasons/\(season)/episodes",
            headers: try authHeaders(session)
        )
        let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] ?? []
        return items.first(where: {
            (($0["episode_number"] as? Int) ?? ($0["number"] as? Int)) == episode
        })?["id"] as? String
    }

    // MARK: - Helpers

    private func installationId(session: ServerSession, headers: [String: String]) async throws -> String {
        if let cached = lock.withLock({ installationIds[session.connection.id] }) {
            return cached
        }
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/api/v2/playback/capabilities",
            headers: headers
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let installId = (obj["installation_id"] as? String)?.nilIfBlank else {
            throw ServerException(.unsupported, "Silo server missing installation_id")
        }
        lock.withLock { installationIds[session.connection.id] = installId }
        return installId
    }

    func buildStartBody(
        installationId: String,
        fileId: String,
        profileId: String,
        legacyQuality: Bool
    ) -> [String: Any] {
        let videoCodecs = ["h264", "hevc", "av1", "vp9", "dolby_vision"]
        let audioCodecs = ["aac", "ac3", "eac3", "flac", "opus", "dts", "truehd"]
        let containers = ["mp4", "mkv", "mov", "webm", "ts"]
        let hdr: [String: Any] = [
            "hdr10": true,
            "hdr10_plus": true,
            "hlg": true,
            "dolby_vision_profiles": [4, 5, 7, 8]
        ]
        var body: [String: Any] = [
            "installation_id": installationId,
            "protocol_version": 3,
            "client_features": ["playback_plan_v3", "direct_stream_resume_v1"],
            "file_id": fileId,
            "profile_id": profileId,
            "playback_attempt_id": UUID().uuidString.lowercased(),
            "quality_preference": legacyQuality ? "original" : "auto",
            "subtitle_fidelity_preference": "preserve",
            "start_position": 0,
            "client_capabilities": [
                "video_evidence": "exact",
                "audio_evidence": "exact",
                "codecs_video": videoCodecs,
                "codecs_video_hardware": videoCodecs,
                "codecs_audio": audioCodecs,
                "containers": containers,
                "max_resolution": "2160p",
                "hdr": true,
                "hdr_details": hdr
            ],
            "client_playback_context": [
                "protocol_version": 3,
                "form_factor": "tv",
                "app_version": appVersion,
                "device": ["platform": "tvos", "model": "Apple TV"],
                "output": ["hdr_details": hdr, "output_context_id": "1"],
                "deliveries": [
                    "original_http": [
                        "enabled": true,
                        "supported_on_device": true,
                        "containers": containers,
                        "video_codecs": videoCodecs,
                        "audio_decode_codecs": audioCodecs,
                        "audio_passthrough_codecs": [] as [String],
                        "features": [] as [String],
                        "auth_header_refresh": false,
                        "validated_claims": ["client_managed_dynamic_range_v1", "client_selected_audio_track_v1"],
                        "transformations": [] as [String]
                    ],
                    "hls": [
                        "enabled": true,
                        "supported_on_device": true,
                        "containers": ["ts", "mp4"],
                        "video_codecs": ["h264", "hevc"],
                        "audio_decode_codecs": ["aac", "ac3", "eac3"],
                        "audio_passthrough_codecs": [] as [String],
                        "features": ["hls"],
                        "auth_header_refresh": false,
                        "validated_claims": [] as [String],
                        "transformations": [] as [String]
                    ]
                ]
            ]
        ]
        if legacyQuality { body["metered"] = false }
        return body
    }

    private func decodeCredential(_ raw: String) throws -> SiloCredential {
        guard let data = raw.data(using: .utf8),
              let cred = try? JSONDecoder().decode(SiloCredential.self, from: data),
              !cred.access.isEmpty, !cred.profileId.isEmpty else {
            throw ServerException(.authRequired, "Invalid Silo credential")
        }
        return cred
    }

    func authHeaders(_ session: ServerSession) throws -> [String: String] {
        let cred = try decodeCredential(session.token)
        var headers: [String: String] = [
            "Authorization": "Bearer \(cred.access)",
            "X-Profile-Id": cred.profileId
        ]
        if let profileToken = cred.profileToken?.nilIfBlank {
            headers["X-Profile-Token"] = profileToken
        }
        return headers
    }

    private func parseTokens(_ obj: [String: Any]) -> SiloTokens? {
        guard let access = (obj["access_token"] as? String)?.nilIfBlank,
              let refresh = (obj["refresh_token"] as? String)?.nilIfBlank else { return nil }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let expiresIn = (obj["expires_in"] as? Int64) ?? (obj["expires_in"] as? Int).map(Int64.init) ?? 3600
        let user = obj["user"] as? [String: Any]
        return SiloTokens(
            access: access,
            refresh: refresh,
            issuedAtMs: nowMs,
            accessExpiresAtMs: nowMs + max(60, expiresIn) * 1000,
            userId: (user?["id"] as? String)?.nilIfBlank ?? "silo-user",
            userName: (user?["username"] as? String)?.nilIfBlank ?? "Silo",
            passwordChangeNeeded: (user?["password_change_required"] as? Bool) ?? false
        )
    }

    private func mapTitle(_ row: [String: Any], session: ServerSession) -> ServerTitle? {
        guard let itemId = (row["id"] as? String)?.nilIfBlank,
              let name = ((row["title"] as? String) ?? (row["name"] as? String))?.nilIfBlank else { return nil }
        let typeStr = (row["type"] as? String)?.lowercased() ?? "movie"
        let isSeries = typeStr == "series" || typeStr == "show"
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: itemId)
        let preview = MetaPreview(
            id: ref.encode(),
            type: isSeries ? .series : .movie,
            rawType: isSeries ? "series" : "movie",
            name: name,
            poster: absoluteURL(session.connection.address, row["poster_url"] as? String),
            background: absoluteURL(session.connection.address, row["backdrop_url"] as? String),
            logo: absoluteURL(session.connection.address, row["logo_url"] as? String),
            description: (row["overview"] as? String)?.nilIfBlank,
            releaseInfo: (row["year"] as? Int).map(String.init),
            imdbRating: (row["rating"] as? Double).map(Float.init),
            genres: row["genres"] as? [String] ?? []
        )
        return ServerTitle(preview: preview, externalIds: extractExternalIds(row))
    }

    private func extractExternalIds(_ row: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        if let imdb = (row["imdb_id"] as? String)?.nilIfBlank { out["imdb"] = imdb }
        if let tmdb = row["tmdb_id"] as? Int { out["tmdb"] = String(tmdb) }
        else if let tmdb = (row["tmdb_id"] as? String)?.nilIfBlank { out["tmdb"] = tmdb }
        if let tvdb = row["tvdb_id"] as? Int { out["tvdb"] = String(tvdb) }
        else if let tvdb = (row["tvdb_id"] as? String)?.nilIfBlank { out["tvdb"] = tvdb }
        if let ext = row["external_ids"] as? [String: Any] {
            if out["imdb"] == nil, let imdb = (ext["imdb"] as? String)?.nilIfBlank { out["imdb"] = imdb }
            if out["tmdb"] == nil, let tmdb = ext["tmdb"] { out["tmdb"] = "\(tmdb)" }
            if out["tvdb"] == nil, let tvdb = ext["tvdb"] { out["tvdb"] = "\(tvdb)" }
        }
        return out
    }

    private func absoluteURL(_ baseUrl: String, _ path: String?) -> String? {
        guard let path = path?.nilIfBlank else { return nil }
        if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            return path
        }
        return baseUrl + (path.hasPrefix("/") ? path : "/\(path)")
    }

    private func execute(
        method: String,
        baseUrl: String,
        path: String,
        headers: [String: String] = [:],
        query: [String: String] = [:],
        body: Data? = nil
    ) async throws -> Data {
        var components = URLComponents(string: baseUrl + path)
        if !query.isEmpty {
            components?.queryItems = query.sorted(by: { $0.key < $1.key }).map {
                URLQueryItem(name: $0.key, value: $0.value)
            }
        }
        guard let url = components?.url else { throw ServerException(.notFound) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Nuvio on Apple TV", forHTTPHeaderField: "User-Agent")
        let devId = mediaServerDeviceId()
        request.setValue(devId, forHTTPHeaderField: "X-Device-ID")
        request.setValue(devId, forHTTPHeaderField: "X-Silo-Device-Id")
        request.setValue("Nuvio", forHTTPHeaderField: "X-Client-Name")
        request.setValue(appVersion, forHTTPHeaderField: "X-Client-Version")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await IntegrationHTTP.session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ServerException(.unreachable, error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300: return data
        case 401: throw ServerException(.authRequired, "Silo HTTP 401")
        case 403: throw ServerException(.forbidden, "Silo HTTP 403")
        case 404: throw ServerException(.notFound, "Silo HTTP 404")
        case 500..<600: throw ServerException(.unreachable, "Silo HTTP \(status)")
        default: throw ServerException(.failed, "Silo HTTP \(status)")
        }
    }

    private func encodeSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }
}
