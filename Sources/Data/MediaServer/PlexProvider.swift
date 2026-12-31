import Foundation

// MARK: - Plex PIN sign-in & server discovery (`PlexAccountClient.kt`)

struct PlexPin: Sendable {
    let id: Int64
    let code: String
    let expiresAt: Date
}

enum PlexPinStatus: Sendable {
    case waiting
    case linked(token: String)
    case expired
}

enum PlexReach: String, Sendable {
    case local = "Local"
    case remote = "Remote"
    case relay = "Relay"
    case offline = "Offline"
}

struct PlexAddress: Hashable, Sendable {
    let uri: String
    let local: Bool
    let relay: Bool
}

struct PlexDiscoveredServer: Identifiable, Hashable, Sendable {
    let machineId: String
    let name: String
    let owned: Bool
    let accessToken: String
    let addresses: [PlexAddress]
    var reach: PlexReach = .offline
    var bestAddress: String?

    var id: String { machineId }
}

struct PlexAccountInfo: Equatable, Sendable {
    let token: String
    let id: String
    let uuid: String
    let name: String
}

/// One member of a Plex Home household — port of upstream `PlexHomeUser`.
struct PlexHomeUser: Identifiable, Hashable, Sendable {
    let id: String
    let uuid: String
    let name: String
    let hasPin: Bool
    let admin: Bool
    let restricted: Bool
}

/// Port of upstream's `PlexAccountClient` (`plex.tv/link` PIN auth + resource discovery).
struct PlexAccountClient: Sendable {
    static let linkPage = "plex.tv/link"
    private let plex: PlexProvider

    init(plex: PlexProvider = PlexProvider()) {
        self.plex = plex
    }

    func startPin() async throws -> PlexPin {
        let data = try await plex.execute(
            method: "POST",
            baseUrl: "https://plex.tv",
            path: "/api/v2/pins",
            token: nil,
            query: ["strong": "true"]
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let id = (obj["id"] as? NSNumber)?.int64Value, id > 0,
              let code = (obj["code"] as? String)?.nilIfBlank else {
            throw ServerException(.failed, "Could not start Plex PIN")
        }
        let expiresIn = max(60, (obj["expiresIn"] as? Int) ?? 600)
        return PlexPin(id: id, code: code, expiresAt: Date().addingTimeInterval(TimeInterval(expiresIn)))
    }

    func checkPin(_ pin: PlexPin) async throws -> PlexPinStatus {
        let data: Data
        do {
            data = try await plex.execute(
                method: "GET",
                baseUrl: "https://plex.tv",
                path: "/api/v2/pins/\(pin.id)",
                token: nil
            )
        } catch let err as ServerException where err.failure == .notFound {
            return Date() >= pin.expiresAt ? .expired : .waiting
        }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if let token = (obj["authToken"] as? String)?.nilIfBlank {
            return .linked(token: token)
        }
        return Date() >= pin.expiresAt ? .expired : .waiting
    }

    func account(token: String) async throws -> PlexAccountInfo {
        let data = try await plex.execute(
            method: "GET",
            baseUrl: "https://plex.tv",
            path: "/api/v2/user",
            token: token
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let idNum = (obj["id"] as? NSNumber)?.int64Value, idNum > 0 else {
            throw ServerException(.failed, "Invalid Plex account response")
        }
        let uuid = (obj["uuid"] as? String)?.nilIfBlank ?? String(idNum)
        let name = (obj["title"] as? String)?.nilIfBlank ?? (obj["username"] as? String)?.nilIfBlank ?? "Plex"
        return PlexAccountInfo(token: token, id: String(idNum), uuid: uuid, name: name)
    }

    func servers(token: String) async throws -> [PlexDiscoveredServer] {
        let data = try await plex.execute(
            method: "GET",
            baseUrl: "https://clients.plex.tv",
            path: "/api/v2/resources",
            token: token,
            query: ["includeHttps": "1", "includeRelay": "1", "includeIPv6": "1"]
        )
        return Self.parseServers(data: data, fallbackToken: token)
    }

    static func parseServers(data: Data, fallbackToken: String) -> [PlexDiscoveredServer] {
        let rows = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            let provides = (row["provides"] as? String ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard provides.contains("server"),
                  let machineId = (row["clientIdentifier"] as? String)?.nilIfBlank else { return nil }
            let owned = (row["owned"] as? Bool) ?? false
            let serverToken = (row["accessToken"] as? String)?.nilIfBlank ?? (owned ? fallbackToken : nil)
            guard let serverToken else { return nil }
            let name = (row["name"] as? String)?.nilIfBlank ?? String(machineId.prefix(8))
            let rawConns = row["connections"] as? [[String: Any]] ?? []
            var addresses: [PlexAddress] = []
            var seen = Set<String>()
            for conn in rawConns {
                let local = (conn["local"] as? Bool) ?? false
                let relay = (conn["relay"] as? Bool) ?? false
                if let uri = (conn["uri"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                   URL(string: uri) != nil, seen.insert(uri).inserted {
                    addresses.append(PlexAddress(uri: uri, local: local, relay: relay))
                }
                // Plain local IP fallback for routers blocking *.plex.direct (DNS rebinding protection).
                if local && !relay,
                   let addr = (conn["address"] as? String)?.nilIfBlank,
                   let port = conn["port"] as? Int, port > 0 {
                    let isIPv6 = (conn["IPv6"] as? Bool) == true || addr.contains(":")
                    let host = isIPv6 ? "[\(addr)]" : addr
                    let plain = "http://\(host):\(port)"
                    if URL(string: plain) != nil, seen.insert(plain).inserted {
                        addresses.append(PlexAddress(uri: plain, local: true, relay: false))
                    }
                }
            }
            return PlexDiscoveredServer(
                machineId: machineId,
                name: name,
                owned: owned,
                accessToken: serverToken,
                addresses: addresses
            )
        }
    }

    func discoverServers(token: String) async throws -> [PlexDiscoveredServer] {
        let parsed = try await servers(token: token)
        // Probe reachability in parallel (prefer Local > Remote > Relay, HTTPS over HTTP).
        return await withTaskGroup(of: PlexDiscoveredServer.self) { group in
            for server in parsed {
                group.addTask { await probeServer(server) }
            }
            var out: [PlexDiscoveredServer] = []
            for await item in group { out.append(item) }
            return out.sorted { lhs, rhs in
                if lhs.reach != rhs.reach { return rank(lhs.reach) < rank(rhs.reach) }
                if lhs.owned != rhs.owned { return lhs.owned && !rhs.owned }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        }
    }

    /// Port of upstream `PlexAccountClient.homeUsers`: returns the account's Plex Home members,
    /// falling back to the signed-in account alone when Plex Home is not enabled (400 / 404).
    func homeUsers(for account: PlexAccountInfo) async throws -> [PlexHomeUser] {
        guard let data = try await plex.executeOrNil(
            method: "GET",
            baseUrl: "https://clients.plex.tv",
            path: "/api/v2/home/users",
            token: account.token,
            acceptedStatuses: [400, 404]
        ) else {
            return [Self.fallbackHomeUser(for: account)]
        }
        return Self.parseHomeUsers(data: data, fallbackAccount: account)
    }

    static func parseHomeUsers(data: Data, fallbackAccount: PlexAccountInfo) -> [PlexHomeUser] {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let rows = obj["users"] as? [[String: Any]] ?? []
        let users: [PlexHomeUser] = rows.compactMap { row in
            guard let uuid = (row["uuid"] as? String)?.nilIfBlank else { return nil }
            let idNum = (row["id"] as? NSNumber)?.int64Value ?? 0
            let title = (row["title"] as? String)?.nilIfBlank
            let username = (row["username"] as? String)?.nilIfBlank
            return PlexHomeUser(
                id: idNum > 0 ? String(idNum) : uuid,
                uuid: uuid,
                name: title ?? username ?? uuid,
                hasPin: (row["protected"] as? Bool) ?? false,
                admin: (row["admin"] as? Bool) ?? false,
                restricted: (row["restricted"] as? Bool) ?? false
            )
        }
        return users.isEmpty ? [fallbackHomeUser(for: fallbackAccount)] : users
    }

    private static func fallbackHomeUser(for account: PlexAccountInfo) -> PlexHomeUser {
        PlexHomeUser(
            id: account.id,
            uuid: account.uuid,
            name: account.name,
            hasPin: false,
            admin: true,
            restricted: false
        )
    }

    /// Port of upstream `PlexAccountClient.switchUser`: returns the chosen Plex Home user's own
    /// account token, or `nil` when Plex rejected the PIN (HTTP 403 / 422).
    func switchUser(
        owner: PlexAccountInfo,
        user: PlexHomeUser,
        pin: String?
    ) async throws -> PlexAccountInfo? {
        if user.uuid == owner.uuid && !user.hasPin { return owner }
        let encodedUUID = user.uuid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? user.uuid
        var query: [String: String] = [:]
        if let trimmed = pin?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            query["pin"] = trimmed
        }
        guard let data = try await plex.executeOrNil(
            method: "POST",
            baseUrl: "https://clients.plex.tv",
            path: "/api/v2/home/users/\(encodedUUID)/switch",
            token: owner.token,
            query: query,
            acceptedStatuses: [403, 422]
        ) else {
            return nil
        }
        return try Self.parseSwitchedAccount(data: data, user: user)
    }

    static func parseSwitchedAccount(data: Data, user: PlexHomeUser) throws -> PlexAccountInfo {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let token = (obj["authToken"] as? String)?.nilIfBlank else {
            throw ServerException(.failed, "Missing Plex authToken for home user")
        }
        return PlexAccountInfo(token: token, id: user.id, uuid: user.uuid, name: user.name)
    }

    /// Port of upstream `PlexProvider.serverFor`: fetches the switched user's own access token for
    /// the already-probed server, preserving its chosen address and reach.
    func serverFor(
        user: PlexAccountInfo,
        owner: PlexAccountInfo,
        server: PlexDiscoveredServer
    ) async throws -> PlexDiscoveredServer {
        if user.uuid == owner.uuid { return server }
        let userServers = try await servers(token: user.token)
        guard var matched = userServers.first(where: { $0.machineId == server.machineId }) else {
            throw ServerException(.forbidden, "This Plex Home user cannot access \(server.name)")
        }
        matched.reach = server.reach
        matched.bestAddress = server.bestAddress
        return matched
    }

    private func probeServer(_ server: PlexDiscoveredServer) async -> PlexDiscoveredServer {
        let candidates = server.addresses.filter { $0.uri.lowercased().hasPrefix("https://") || $0.local }
        var answered: [PlexAddress] = []
        await withTaskGroup(of: PlexAddress?.self) { group in
            for addr in candidates {
                group.addTask {
                    guard let id = try? await plex.machineIdentifier(baseUrl: addr.uri, token: server.accessToken),
                          id == server.machineId else { return nil }
                    return addr
                }
            }
            for await result in group {
                if let addr = result { answered.append(addr) }
            }
        }
        let best = answered.min { a, b in
            let ra = a.relay ? 2 : (a.local ? 0 : 1)
            let rb = b.relay ? 2 : (b.local ? 0 : 1)
            if ra != rb { return ra < rb }
            return a.uri.lowercased().hasPrefix("https://") && !b.uri.lowercased().hasPrefix("https://")
        }
        var copy = server
        if let best {
            copy.bestAddress = best.uri
            copy.reach = best.relay ? .relay : (best.local ? .local : .remote)
        } else {
            copy.reach = .offline
            copy.bestAddress = nil
        }
        return copy
    }

    private func rank(_ reach: PlexReach) -> Int {
        switch reach {
        case .local: return 0
        case .remote: return 1
        case .relay: return 2
        case .offline: return 3
        }
    }
}

// MARK: - Plex Media Server Provider (`PlexProvider.kt`)

struct PlexProvider: MediaServerProvider, Sendable {
    let appVersion: String

    init(appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0") {
        self.appVersion = appVersion
    }

    var id: String { "plex" }
    var displayName: String { "Plex" }
    var minimumVersion: String { "1.32" }

    func machineIdentifier(baseUrl: String, token: String) async throws -> String? {
        let data = try await execute(method: "GET", baseUrl: baseUrl, path: "/identity", token: token)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let container = obj?["MediaContainer"] as? [String: Any] ?? obj
        return (container?["machineIdentifier"] as? String)?.nilIfBlank
    }

    // MARK: - Libraries

    func libraries(session: ServerSession) async throws -> [ServerLibrary] {
        let data = try await execute(method: "GET", baseUrl: session.connection.address, path: "/library/sections", token: session.token)
        let container = mediaContainer(data)
        let dirs = container["Directory"] as? [[String: Any]] ?? []
        return dirs.compactMap { dir -> ServerLibrary? in
            guard let key = stringValue(dir["key"]),
                  let title = (dir["title"] as? String)?.nilIfBlank else { return nil }
            let type = (dir["type"] as? String)?.lowercased()
            let kind: ServerMediaKind
            switch type {
            case "movie": kind = .movie
            case "show": kind = .series
            default: return nil
            }
            return ServerLibrary(id: key, name: title, kind: kind, selected: true)
        }
    }

    // MARK: - Library page

    func libraryPage(
        session: ServerSession,
        library: ServerLibrary,
        start: Int,
        limit: Int
    ) async throws -> ServerPage<ServerTitle> {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/library/sections/\(library.id)/all",
            token: session.token,
            query: [
                "X-Plex-Container-Start": String(max(0, start)),
                "X-Plex-Container-Size": String(max(1, limit)),
                "sort": "addedAt:desc",
                "includeGuids": "1"
            ]
        )
        let container = mediaContainer(data)
        let rows = container["Metadata"] as? [[String: Any]] ?? []
        let total = container["totalSize"] as? Int ?? container["size"] as? Int
        return ServerPage(items: rows.compactMap { mapTitle($0, session: session) }, totalCount: total)
    }

    // MARK: - Search

    func search(
        session: ServerSession,
        kind: ServerMediaKind,
        libraries: [ServerLibrary],
        query searchText: String,
        limit: Int
    ) async throws -> [ServerTitle] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var results: [ServerTitle] = []
        for lib in libraries where lib.holds(kind) {
            let data = try await execute(
                method: "GET",
                baseUrl: session.connection.address,
                path: "/library/sections/\(lib.id)/all",
                token: session.token,
                query: [
                    "title": trimmed,
                    "X-Plex-Container-Start": "0",
                    "X-Plex-Container-Size": String(max(1, limit)),
                    "includeGuids": "1"
                ]
            )
            let rows = mediaContainer(data)["Metadata"] as? [[String: Any]] ?? []
            results.append(contentsOf: rows.compactMap { mapTitle($0, session: session) })
        }
        return Array(results.prefix(limit))
    }

    // MARK: - Details

    func details(session: ServerSession, itemId: String) async throws -> ServerItemDetails {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/library/metadata/\(itemId)",
            token: session.token,
            query: ["includeGuids": "1"]
        )
        guard let row = (mediaContainer(data)["Metadata"] as? [[String: Any]])?.first else {
            throw ServerException(.notFound)
        }
        let typeStr = (row["type"] as? String)?.lowercased() ?? "movie"
        let isSeries = typeStr == "show"
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: itemId)
        let externalIds = extractGuids(row["Guid"] as? [[String: Any]])
        let name = (row["title"] as? String)?.nilIfBlank ?? "Untitled"
        let year = (row["year"] as? Int).map(String.init)
        let durationMs = (row["duration"] as? Int64) ?? (row["duration"] as? Int).map(Int64.init)
        let genres = (row["Genre"] as? [[String: Any]] ?? []).compactMap { ($0["tag"] as? String)?.nilIfBlank }
        let cast = (row["Role"] as? [[String: Any]] ?? []).compactMap { role -> MetaCastMember? in
            guard let pName = (role["tag"] as? String)?.nilIfBlank else { return nil }
            let character = (role["role"] as? String)?.nilIfBlank
            let photo = (role["thumb"] as? String)?.nilIfBlank
            return MetaCastMember(name: pName, character: character, photo: photo, tmdbId: nil)
        }

        var videos: [Video] = []
        var userStates: [ServerUserState] = []

        if isSeries {
            let epData = try await execute(
                method: "GET",
                baseUrl: session.connection.address,
                path: "/library/metadata/\(itemId)/allLeaves",
                token: session.token,
                query: ["includeGuids": "1"]
            )
            let epRows = mediaContainer(epData)["Metadata"] as? [[String: Any]] ?? []
            for ep in epRows {
                guard let epKey = stringValue(ep["ratingKey"]) else { continue }
                let epRef = ServerItemRef(connectionId: session.connection.id, itemId: epKey).encode()
                let seasonNum = ep["parentIndex"] as? Int ?? 1
                let epNum = ep["index"] as? Int ?? 0
                let epTitle = (ep["title"] as? String)?.nilIfBlank ?? "Episode \(epNum)"
                let epDur = (ep["duration"] as? Int).map { "\($0 / 60_000) min" }
                videos.append(Video(
                    id: epRef,
                    name: epTitle,
                    title: epTitle,
                    released: ep["originallyAvailableAt"] as? String,
                    thumbnail: artworkURL(session: session, path: ep["thumb"] as? String),
                    season: seasonNum,
                    episode: epNum,
                    overview: (ep["summary"] as? String)?.nilIfBlank,
                    runtime: epDur
                ))
                if let state = parseUserState(ep, videoId: epRef, season: seasonNum, episode: epNum, title: epTitle) {
                    userStates.append(state)
                }
            }
        } else if let state = parseUserState(row, videoId: ref.encode(), season: nil, episode: nil, title: name) {
            userStates.append(state)
        }

        let meta = Meta(
            id: ref.encode(),
            type: isSeries ? .series : .movie,
            rawType: isSeries ? "series" : "movie",
            name: name,
            poster: artworkURL(session: session, path: row["thumb"] as? String),
            background: artworkURL(session: session, path: row["art"] as? String),
            logo: nil,
            description: (row["summary"] as? String)?.nilIfBlank,
            releaseInfo: year,
            imdbRating: ((row["audienceRating"] as? Double) ?? (row["rating"] as? Double)).map(Float.init),
            genres: genres,
            runtime: durationMs.map { "\($0 / 60_000) min" },
            castMembers: cast,
            videos: videos,
            ageRating: (row["contentRating"] as? String)?.nilIfBlank,
            imdbId: externalIds["imdb"]
        )
        return ServerItemDetails(meta: meta, externalIds: externalIds, userStates: userStates)
    }

    // MARK: - Candidates & Playback

    func candidates(session: ServerSession, itemId: String) async throws -> [ServerCandidate] {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/library/metadata/\(itemId)",
            token: session.token
        )
        guard let row = (mediaContainer(data)["Metadata"] as? [[String: Any]])?.first else {
            throw ServerException(.notFound)
        }
        let mediaList = row["Media"] as? [[String: Any]] ?? []
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: itemId)
        var out: [ServerCandidate] = []
        for media in mediaList {
            let parts = media["Part"] as? [[String: Any]] ?? []
            guard let part = parts.first, let partId = stringValue(part["id"]) else { continue }
            let width = media["width"] as? Int
            let height = media["height"] as? Int
            let res = ServerMediaFacts.lines(width: width, height: height)
                ?? ServerMediaFacts.lines(label: media["videoResolution"] as? String)
            let codec = ServerMediaFacts.codecLabel(media["videoCodec"] as? String)
            let bitrate = (media["bitrate"] as? Int64) ?? (media["bitrate"] as? Int).map(Int64.init)
            let sizeBytes = (part["size"] as? Int64) ?? (part["size"] as? Int).map(Int64.init)
            let filePath = part["file"] as? String
            let filename = filePath.map { ($0 as NSString).lastPathComponent }
            let container = (media["container"] as? String)?.uppercased()
            let audioCodec = (media["audioCodec"] as? String)?.uppercased()
            let channels = media["audioChannels"] as? Int

            var labels: [String] = []
            if let audioCodec {
                labels.append(channels.map { "\(audioCodec) \($0)ch" } ?? audioCodec)
            }
            let facts = ServerMediaFacts(resolution: res, videoCodec: codec, labels: labels, bitrateKbps: bitrate)
            let titleParts = [session.connection.name, facts.resolutionLabel, codec].compactMap { $0 }
            var descParts: [String] = []
            if let first = labels.first { descParts.append(first) }
            if let container { descParts.append(container) }
            if let sizeBytes, sizeBytes > 0 {
                descParts.append(String(format: "%.2f GB", Double(sizeBytes) / 1_073_741_824.0))
            }
            out.append(ServerCandidate(
                target: ServerPlaybackTarget(item: ref, mediaSourceId: partId),
                title: titleParts.joined(separator: " · "),
                description: descParts.isEmpty ? filename : descParts.joined(separator: " · "),
                filename: filename,
                sizeBytes: sizeBytes,
                media: facts
            ))
        }
        return out
    }

    func preparePlayback(session: ServerSession, target: ServerPlaybackTarget) async throws -> ServerPlaybackSession {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/library/metadata/\(target.item.itemId)",
            token: session.token
        )
        guard let row = (mediaContainer(data)["Metadata"] as? [[String: Any]])?.first else {
            throw ServerException(.notFound)
        }
        let mediaList = row["Media"] as? [[String: Any]] ?? []
        let allParts = mediaList.flatMap { $0["Part"] as? [[String: Any]] ?? [] }
        let part = allParts.first { stringValue($0["id"]) == target.mediaSourceId } ?? allParts.first
        guard let part, let partKey = (part["key"] as? String)?.nilIfBlank else {
            throw ServerException(.notFound, "No playable Plex part")
        }
        let partId = stringValue(part["id"]) ?? target.item.itemId
        let url = buildURL(baseUrl: session.connection.address, path: partKey, query: ["X-Plex-Token": session.token])
        let durationMs = (row["duration"] as? Int64) ?? (row["duration"] as? Int).map(Int64.init)

        let streams = part["Stream"] as? [[String: Any]] ?? []
        let subtitles: [Subtitle] = streams.compactMap { stream in
            guard (stream["streamType"] as? Int) == 3,
                  let key = (stream["key"] as? String)?.nilIfBlank else { return nil }
            let subId = stringValue(stream["id"]) ?? key
            let lang = (stream["languageCode"] as? String)?.nilIfBlank ?? (stream["language"] as? String)?.nilIfBlank ?? "und"
            let label = (stream["displayTitle"] as? String)?.nilIfBlank ?? lang
            let subURL = buildURL(baseUrl: session.connection.address, path: key, query: ["X-Plex-Token": session.token])
            return Subtitle(
                id: "plex-sub-\(subId)",
                url: subURL,
                lang: lang,
                addonName: "\(session.connection.name) · \(label)"
            )
        }

        return ServerPlaybackSession(
            target: target,
            mediaSourceId: partId,
            url: url,
            headers: plexHeaders(token: session.token),
            subtitles: subtitles,
            playSessionId: UUID().uuidString.lowercased(),
            playMethod: .directPlay,
            durationMs: durationMs
        )
    }

    // MARK: - Timeline reporting & scrobble

    func report(session: ServerSession, playback: ServerPlaybackSession, event: ServerPlaybackEvent) async {
        let state: String
        switch event.type {
        case .start, .resume: state = "playing"
        case .pause: state = "paused"
        case .stop: state = "stopped"
        case .progress: state = event.isPaused ? "paused" : "playing"
        }
        var query: [String: String] = [
            "ratingKey": playback.target.item.itemId,
            "key": "/library/metadata/\(playback.target.item.itemId)",
            "state": state,
            "time": String(max(0, event.positionMs))
        ]
        if let duration = playback.durationMs, duration > 0 {
            query["duration"] = String(duration)
        }
        _ = try? await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/:/timeline",
            token: session.token,
            query: query
        )
    }

    func setPlayed(session: ServerSession, itemId: String, played: Bool) async throws {
        _ = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: played ? "/:/scrobble" : "/:/unscrobble",
            token: session.token,
            query: ["key": itemId, "identifier": "com.plexapp.plugins.library"]
        )
    }

    // MARK: - Title lookup & episode finder

    func lookupTitle(
        session: ServerSession,
        library: ServerLibrary,
        query titleQuery: ServerTitleQuery
    ) async throws -> [ServerIndexEntry] {
        // Plex supports `guid=imdb://tt...` / `tmdb://...` / `tvdb://...` directly, falling back to title.
        var queryParams: [String: String] = ["includeGuids": "1", "X-Plex-Container-Size": "25"]
        if let imdb = titleQuery.ids["imdb"] {
            queryParams["guid"] = "imdb://\(imdb)"
        } else if let tmdb = titleQuery.ids["tmdb"] {
            queryParams["guid"] = "tmdb://\(tmdb)"
        } else if let tvdb = titleQuery.ids["tvdb"] {
            queryParams["guid"] = "tvdb://\(tvdb)"
        } else if let name = titleQuery.name?.nilIfBlank {
            queryParams["title"] = name
        } else {
            return []
        }

        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/library/sections/\(library.id)/all",
            token: session.token,
            query: queryParams
        )
        var rows = mediaContainer(data)["Metadata"] as? [[String: Any]] ?? []
        if rows.isEmpty, queryParams["guid"] != nil, let name = titleQuery.name?.nilIfBlank {
            let fallbackData = try await execute(
                method: "GET",
                baseUrl: session.connection.address,
                path: "/library/sections/\(library.id)/all",
                token: session.token,
                query: ["title": name, "includeGuids": "1", "X-Plex-Container-Size": "25"]
            )
            rows = mediaContainer(fallbackData)["Metadata"] as? [[String: Any]] ?? []
        }
        return rows.compactMap { row -> ServerIndexEntry? in
            guard let key = stringValue(row["ratingKey"]) else { return nil }
            return ServerIndexEntry(
                itemId: key,
                ids: extractGuids(row["Guid"] as? [[String: Any]]),
                year: row["year"] as? Int,
                title: row["title"] as? String
            )
        }
    }

    func findEpisode(session: ServerSession, seriesItemId: String, season: Int, episode: Int) async throws -> String? {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "/library/metadata/\(seriesItemId)/allLeaves",
            token: session.token
        )
        let rows = mediaContainer(data)["Metadata"] as? [[String: Any]] ?? []
        return rows.first(where: {
            ($0["parentIndex"] as? Int) == season && ($0["index"] as? Int) == episode
        }).flatMap { stringValue($0["ratingKey"]) }
    }

    // MARK: - Helpers

    private func mapTitle(_ row: [String: Any], session: ServerSession) -> ServerTitle? {
        guard let key = stringValue(row["ratingKey"]),
              let title = (row["title"] as? String)?.nilIfBlank else { return nil }
        let isSeries = (row["type"] as? String)?.lowercased() == "show"
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: key)
        let ids = extractGuids(row["Guid"] as? [[String: Any]])
        let genres = (row["Genre"] as? [[String: Any]] ?? []).compactMap { ($0["tag"] as? String)?.nilIfBlank }
        let preview = MetaPreview(
            id: ref.encode(),
            type: isSeries ? .series : .movie,
            rawType: isSeries ? "series" : "movie",
            name: title,
            poster: artworkURL(session: session, path: row["thumb"] as? String),
            background: artworkURL(session: session, path: row["art"] as? String),
            logo: nil,
            description: (row["summary"] as? String)?.nilIfBlank,
            releaseInfo: (row["year"] as? Int).map(String.init),
            imdbRating: ((row["audienceRating"] as? Double) ?? (row["rating"] as? Double)).map(Float.init),
            genres: genres
        )
        return ServerTitle(preview: preview, externalIds: ids)
    }

    private func parseUserState(
        _ row: [String: Any],
        videoId: String,
        season: Int?,
        episode: Int?,
        title: String?
    ) -> ServerUserState? {
        let viewCount = row["viewCount"] as? Int ?? 0
        let viewOffset = (row["viewOffset"] as? Int64) ?? (row["viewOffset"] as? Int).map(Int64.init) ?? 0
        let duration = (row["duration"] as? Int64) ?? (row["duration"] as? Int).map(Int64.init) ?? 0
        guard viewCount > 0 || viewOffset > 0 else { return nil }
        return ServerUserState(
            videoId: videoId,
            positionMs: viewOffset,
            durationMs: duration,
            played: viewCount > 0,
            lastPlayedEpochMs: (row["lastViewedAt"] as? Int64).map { $0 * 1000 },
            season: season,
            episode: episode,
            title: title
        )
    }

    private func extractGuids(_ guids: [[String: Any]]?) -> [String: String] {
        guard let guids else { return [:] }
        var out: [String: String] = [:]
        for item in guids {
            guard let raw = (item["id"] as? String)?.nilIfBlank else { continue }
            if raw.lowercased().hasPrefix("imdb://") {
                out["imdb"] = String(raw.dropFirst("imdb://".count))
            } else if raw.lowercased().hasPrefix("tmdb://") {
                out["tmdb"] = String(raw.dropFirst("tmdb://".count))
            } else if raw.lowercased().hasPrefix("tvdb://") {
                out["tvdb"] = String(raw.dropFirst("tvdb://".count))
            }
        }
        return out
    }

    private func artworkURL(session: ServerSession, path: String?) -> String? {
        guard let path = path?.nilIfBlank else { return nil }
        if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            return path
        }
        return buildURL(baseUrl: session.connection.address, path: path, query: ["X-Plex-Token": session.token])
    }

    private func mediaContainer(_ data: Data) -> [String: Any] {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return obj["MediaContainer"] as? [String: Any] ?? obj
    }

    func plexHeaders(token: String?) -> [String: String] {
        var headers = [
            "Accept": "application/json",
            "X-Plex-Product": "Nuvio",
            "X-Plex-Version": appVersion,
            "X-Plex-Client-Identifier": mediaServerDeviceId(),
            "X-Plex-Platform": "tvOS",
            "X-Plex-Device": "Apple TV",
            "X-Plex-Device-Name": "Nuvio on Apple TV",
            "X-Plex-Provides": "player"
        ]
        if let token, !token.isEmpty { headers["X-Plex-Token"] = token }
        return headers
    }

    func execute(
        method: String,
        baseUrl: String,
        path: String,
        token: String?,
        query: [String: String] = [:]
    ) async throws -> Data {
        guard let data = try await executeOrNil(
            method: method,
            baseUrl: baseUrl,
            path: path,
            token: token,
            query: query,
            acceptedStatuses: []
        ) else {
            throw ServerException(.failed)
        }
        return data
    }

    func executeOrNil(
        method: String,
        baseUrl: String,
        path: String,
        token: String?,
        query: [String: String] = [:],
        acceptedStatuses: Set<Int>
    ) async throws -> Data? {
        let urlStr = buildURL(baseUrl: baseUrl, path: path, query: query)
        guard let url = URL(string: urlStr) else { throw ServerException(.notFound) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (k, v) in plexHeaders(token: token) { request.setValue(v, forHTTPHeaderField: k) }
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
        if acceptedStatuses.contains(status) { return nil }
        switch status {
        case 200..<300: return data
        case 401: throw ServerException(.authRequired, "HTTP 401")
        case 403: throw ServerException(.forbidden, "HTTP 403")
        case 404: throw ServerException(.notFound, "HTTP 404")
        case 500..<600: throw ServerException(.unreachable, "HTTP \(status)")
        default: throw ServerException(.failed, "HTTP \(status)")
        }
    }

    private func buildURL(baseUrl: String, path: String, query: [String: String]) -> String {
        var components = URLComponents(string: baseUrl + path)
        if !query.isEmpty {
            components?.queryItems = query.sorted(by: { $0.key < $1.key }).map {
                URLQueryItem(name: $0.key, value: $0.value)
            }
        }
        return components?.url?.absoluteString ?? (baseUrl + path)
    }

    private func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String { return s.nilIfBlank }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }
}
