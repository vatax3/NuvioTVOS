import Foundation

/// Shared MediaBrowser HTTP backend for both **Jellyfin** and **Emby** — port of upstream's
/// `MediaBrowserClient.kt`, `MediaBrowserProvider.kt`, `JellyfinProvider.kt`, and `EmbyProvider.kt`.
struct MediaBrowserProvider: MediaServerProvider, Sendable {
    enum Flavor: String, Sendable {
        case jellyfin
        case emby
    }

    let flavor: Flavor
    let appVersion: String

    init(flavor: Flavor, appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0") {
        self.flavor = flavor
        self.appVersion = appVersion
    }

    var id: String { flavor.rawValue }
    var displayName: String { flavor == .jellyfin ? "Jellyfin" : "Emby" }
    var minimumVersion: String { flavor == .jellyfin ? "10.9" : "4.7" }
    var apiPath: String { flavor == .jellyfin ? "" : "/emby" }
    var authHeaderName: String { flavor == .jellyfin ? "Authorization" : "X-Emby-Authorization" }

    // MARK: - Sign in

    func signIn(address: String, username: String, password: String) async throws -> ServerSignIn {
        guard let normalized = normalizeMediaServerAddress(address, apiPath: apiPath) else {
            throw ServerException(.unreachable, "Invalid server address")
        }
        let infoData = try await execute(method: "GET", baseUrl: normalized, path: "\(apiPath)/System/Info/Public", token: nil)
        let info = (try? JSONSerialization.jsonObject(with: infoData)) as? [String: Any] ?? [:]
        if flavor == .emby, let product = info["ProductName"] as? String,
           product.localizedCaseInsensitiveContains("Jellyfin") {
            throw ServerException(.unsupported, "This is a Jellyfin server — add it as Jellyfin instead.")
        }

        let authBody = try JSONSerialization.data(withJSONObject: [
            "Username": username,
            "Pw": password
        ])
        let authData = try await execute(
            method: "POST",
            baseUrl: normalized,
            path: "\(apiPath)/Users/AuthenticateByName",
            token: nil,
            body: authBody
        )
        guard let authObj = (try? JSONSerialization.jsonObject(with: authData)) as? [String: Any],
              let token = (authObj["AccessToken"] as? String)?.nilIfBlank,
              let userObj = authObj["User"] as? [String: Any],
              let userId = (userObj["Id"] as? String)?.nilIfBlank else {
            throw ServerException(.authRequired, "Invalid username or password")
        }
        let userName = (userObj["Name"] as? String)?.nilIfBlank ?? username
        let serverId = (authObj["ServerId"] as? String)?.nilIfBlank
            ?? (info["Id"] as? String)?.nilIfBlank
            ?? normalized
        let serverName = (info["ServerName"] as? String)?.nilIfBlank ?? displayName

        return ServerSignIn(
            address: normalized,
            serverName: serverName,
            serverId: serverId,
            userId: userId,
            userName: userName,
            token: token
        )
    }

    // MARK: - Libraries

    func libraries(session: ServerSession) async throws -> [ServerLibrary] {
        let (path, query) = viewsEndpoint(userId: session.connection.remoteUserId)
        let data = try await execute(method: "GET", baseUrl: session.connection.address, path: path, token: session.token, query: query)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let items = obj["Items"] as? [[String: Any]] ?? []
        return items.compactMap { row -> ServerLibrary? in
            guard let id = (row["Id"] as? String)?.nilIfBlank,
                  let name = (row["Name"] as? String)?.nilIfBlank else { return nil }
            let colType = (row["CollectionType"] as? String)?.lowercased() ?? ""
            let kind: ServerMediaKind
            switch colType {
            case "movies": kind = .movie
            case "tvshows": kind = .series
            case "boxsets": kind = .collection
            case "mixed", "": kind = .mixed
            default: return nil
            }
            return ServerLibrary(id: id, name: name, kind: kind, selected: true)
        }
    }

    // MARK: - Library page

    func libraryPage(
        session: ServerSession,
        library: ServerLibrary,
        start: Int,
        limit: Int
    ) async throws -> ServerPage<ServerTitle> {
        var (path, query) = itemsEndpoint(userId: session.connection.remoteUserId)
        query["ParentId"] = library.id
        query["StartIndex"] = String(max(0, start))
        query["Limit"] = String(max(1, limit))
        query["Recursive"] = "true"
        query["SortBy"] = "DateCreated,SortName"
        query["SortOrder"] = "Descending"
        query["Fields"] = "Overview,Genres,ProviderIds,DateCreated,ProductionYear,CommunityRating,OfficialRating,RunTimeTicks"
        switch library.kind {
        case .movie: query["IncludeItemTypes"] = "Movie"
        case .series: query["IncludeItemTypes"] = "Series"
        case .collection: query["IncludeItemTypes"] = "BoxSet"
        case .mixed: query["IncludeItemTypes"] = "Movie,Series"
        }
        let data = try await execute(method: "GET", baseUrl: session.connection.address, path: path, token: session.token, query: query)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let rows = obj["Items"] as? [[String: Any]] ?? []
        let total = obj["TotalRecordCount"] as? Int
        let titles = rows.compactMap { mapTitle($0, session: session) }
        return ServerPage(items: titles, totalCount: total)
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
        var (path, query) = itemsEndpoint(userId: session.connection.remoteUserId)
        query["SearchTerm"] = trimmed
        query["Recursive"] = "true"
        query["Limit"] = String(max(1, limit))
        query["Fields"] = "Overview,Genres,ProviderIds,ProductionYear,CommunityRating,OfficialRating"
        query["IncludeItemTypes"] = kind == .movie ? "Movie" : (kind == .series ? "Series" : "Movie,Series")
        let data = try await execute(method: "GET", baseUrl: session.connection.address, path: path, token: session.token, query: query)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let rows = obj["Items"] as? [[String: Any]] ?? []
        return rows.compactMap { mapTitle($0, session: session) }
    }

    // MARK: - Details

    func details(session: ServerSession, itemId: String) async throws -> ServerItemDetails {
        var (path, query) = itemEndpoint(userId: session.connection.remoteUserId, itemId: itemId)
        query["Fields"] = "Overview,Genres,ProviderIds,People,Studios,ProductionYear,CommunityRating,OfficialRating,RunTimeTicks,Taglines"
        let data = try await execute(method: "GET", baseUrl: session.connection.address, path: path, token: session.token, query: query)
        guard let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ServerException(.notFound)
        }
        let typeStr = (row["Type"] as? String)?.lowercased() ?? "movie"
        let isSeries = typeStr == "series"
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: itemId)
        let externalIds = extractProviderIds(row["ProviderIds"] as? [String: Any])
        let name = (row["Name"] as? String)?.nilIfBlank ?? "Untitled"
        let year = (row["ProductionYear"] as? Int).map(String.init)
        let runtimeMinutes = (row["RunTimeTicks"] as? Int64).map { Int($0 / 600_000_000) }
        let people = (row["People"] as? [[String: Any]] ?? []).compactMap { person -> MetaCastMember? in
            guard let pName = (person["Name"] as? String)?.nilIfBlank else { return nil }
            let pId = (person["Id"] as? String)?.nilIfBlank
            let role = (person["Role"] as? String)?.nilIfBlank ?? (person["Type"] as? String)?.nilIfBlank
            let photo = pId.map { imageURL(session: session, itemId: $0, kind: "Primary", maxWidth: 320) }
            return MetaCastMember(name: pName, character: role, photo: photo, tmdbId: nil)
        }

        var videos: [Video] = []
        var userStates: [ServerUserState] = []

        if isSeries {
            let epQuery: [String: String] = [
                "UserId": session.connection.remoteUserId,
                "Fields": "Overview,DateCreated,PremiereDate,RunTimeTicks"
            ]
            let epData = try await execute(
                method: "GET",
                baseUrl: session.connection.address,
                path: "\(apiPath)/Shows/\(encodeSegment(itemId))/Episodes",
                token: session.token,
                query: epQuery
            )
            let epObj = (try? JSONSerialization.jsonObject(with: epData)) as? [String: Any] ?? [:]
            let epRows = epObj["Items"] as? [[String: Any]] ?? []
            for ep in epRows {
                guard let epId = (ep["Id"] as? String)?.nilIfBlank else { continue }
                let epRef = ServerItemRef(connectionId: session.connection.id, itemId: epId).encode()
                let seasonNum = ep["ParentIndexNumber"] as? Int ?? 1
                let epNum = ep["IndexNumber"] as? Int ?? 0
                let epTitle = (ep["Name"] as? String)?.nilIfBlank ?? "Episode \(epNum)"
                let epOverview = (ep["Overview"] as? String)?.nilIfBlank
                let epRuntime = (ep["RunTimeTicks"] as? Int64).map { "\($0 / 600_000_000) min" }
                let thumb = imageURL(session: session, itemId: epId, kind: "Primary", maxWidth: 640)
                videos.append(Video(
                    id: epRef,
                    name: epTitle,
                    title: epTitle,
                    released: ep["PremiereDate"] as? String,
                    thumbnail: thumb,
                    season: seasonNum,
                    episode: epNum,
                    overview: epOverview,
                    runtime: epRuntime
                ))
                if let state = parseUserData(ep, videoId: epRef, season: seasonNum, episode: epNum, title: epTitle) {
                    userStates.append(state)
                }
            }
        } else if let state = parseUserData(row, videoId: ref.encode(), season: nil, episode: nil, title: name) {
            userStates.append(state)
        }

        let meta = Meta(
            id: ref.encode(),
            type: isSeries ? .series : .movie,
            rawType: isSeries ? "series" : "movie",
            name: name,
            poster: imageURL(session: session, itemId: itemId, kind: "Primary", maxWidth: 600),
            background: imageURL(session: session, itemId: itemId, kind: "Backdrop", maxWidth: 1920),
            logo: imageURL(session: session, itemId: itemId, kind: "Logo", maxWidth: 800),
            description: (row["Overview"] as? String)?.nilIfBlank,
            releaseInfo: year,
            imdbRating: (row["CommunityRating"] as? Double).map(Float.init),
            genres: row["Genres"] as? [String] ?? [],
            runtime: runtimeMinutes.map { "\($0) min" },
            castMembers: people,
            videos: videos,
            ageRating: (row["OfficialRating"] as? String)?.nilIfBlank,
            imdbId: externalIds["imdb"]
        )
        return ServerItemDetails(meta: meta, externalIds: externalIds, userStates: userStates)
    }

    // MARK: - Candidates & Playback

    func candidates(session: ServerSession, itemId: String) async throws -> [ServerCandidate] {
        let info = try await playbackInfo(session: session, itemId: itemId)
        let sources = info["MediaSources"] as? [[String: Any]] ?? []
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: itemId)
        return sources.compactMap { src -> ServerCandidate? in
            guard let sourceId = (src["Id"] as? String)?.nilIfBlank else { return nil }
            let mediaStreams = src["MediaStreams"] as? [[String: Any]] ?? []
            let video = mediaStreams.first { ($0["Type"] as? String)?.lowercased() == "video" }
            let audios = mediaStreams.filter { ($0["Type"] as? String)?.lowercased() == "audio" }
            let width = video?["Width"] as? Int
            let height = video?["Height"] as? Int
            let resolution = ServerMediaFacts.lines(width: width, height: height)
            let codec = ServerMediaFacts.codecLabel(video?["Codec"] as? String)
            let bitrateBps = (src["Bitrate"] as? Int64) ?? (src["Bitrate"] as? Int).map(Int64.init)
            let sizeBytes = (src["Size"] as? Int64) ?? (src["Size"] as? Int).map(Int64.init)
            let pathStr = src["Path"] as? String
            let filename = pathStr.map { ($0 as NSString).lastPathComponent } ?? (src["Name"] as? String)
            let container = (src["Container"] as? String)?.uppercased()

            var labels: [String] = []
            if let vTitle = ServerMediaFacts.withoutTitle(display: video?["DisplayTitle"] as? String, title: video?["Title"] as? String) {
                labels.append(vTitle)
            }
            for audio in audios.prefix(2) {
                if let aTitle = ServerMediaFacts.withoutTitle(display: audio["DisplayTitle"] as? String, title: audio["Title"] as? String) {
                    labels.append(aTitle)
                }
            }
            let facts = ServerMediaFacts(
                resolution: resolution,
                videoCodec: codec,
                labels: labels,
                bitrateKbps: bitrateBps.map { $0 / 1000 }
            )
            let titleParts = [session.connection.name, facts.resolutionLabel, codec].compactMap { $0 }
            var descParts: [String] = []
            if let first = labels.first { descParts.append(first) }
            if let container { descParts.append(container) }
            if let sizeBytes, sizeBytes > 0 {
                let gb = Double(sizeBytes) / 1_073_741_824.0
                descParts.append(String(format: "%.2f GB", gb))
            }
            return ServerCandidate(
                target: ServerPlaybackTarget(item: ref, mediaSourceId: sourceId),
                title: titleParts.joined(separator: " · "),
                description: descParts.isEmpty ? filename : descParts.joined(separator: " · "),
                filename: filename,
                sizeBytes: sizeBytes,
                media: facts
            )
        }
    }

    func preparePlayback(session: ServerSession, target: ServerPlaybackTarget) async throws -> ServerPlaybackSession {
        let info = try await playbackInfo(session: session, itemId: target.item.itemId)
        let sources = info["MediaSources"] as? [[String: Any]] ?? []
        let chosen = sources.first { ($0["Id"] as? String) == target.mediaSourceId } ?? sources.first
        guard let source = chosen, let sourceId = (source["Id"] as? String)?.nilIfBlank else {
            throw ServerException(.notFound, "No playable media source")
        }
        let playSessionId = info["PlaySessionId"] as? String
        let durationMs = (source["RunTimeTicks"] as? Int64).map { $0 / 10_000 }
        let streamURL = buildURL(
            baseUrl: session.connection.address,
            path: "\(apiPath)/Videos/\(encodeSegment(target.item.itemId))/stream",
            query: [
                "static": "true",
                "mediaSourceId": sourceId,
                "api_key": session.token
            ]
        )

        let mediaStreams = source["MediaStreams"] as? [[String: Any]] ?? []
        let subtitles: [Subtitle] = mediaStreams.compactMap { stream in
            guard (stream["Type"] as? String)?.lowercased() == "subtitle",
                  let index = stream["Index"] as? Int else { return nil }
            let isExternal = (stream["IsExternal"] as? Bool) ?? false
            let isText = (stream["IsTextSubtitleStream"] as? Bool) ?? true
            guard isExternal || isText else { return nil }
            let subURL = buildURL(
                baseUrl: session.connection.address,
                path: "\(apiPath)/Videos/\(encodeSegment(target.item.itemId))/\(encodeSegment(sourceId))/Subtitles/\(index)/Stream.vtt",
                query: ["api_key": session.token]
            )
            let lang = (stream["Language"] as? String)?.nilIfBlank ?? "und"
            let label = (stream["DisplayTitle"] as? String)?.nilIfBlank ?? lang
            return Subtitle(
                id: "srv-sub-\(sourceId)-\(index)",
                url: subURL,
                lang: lang,
                addonName: "\(session.connection.name) · \(label)"
            )
        }

        return ServerPlaybackSession(
            target: target,
            mediaSourceId: sourceId,
            url: streamURL,
            headers: [authHeaderName: authorizationHeaderValue(token: session.token)],
            subtitles: subtitles,
            playSessionId: playSessionId,
            playMethod: .directPlay,
            durationMs: durationMs
        )
    }

    // MARK: - Playback reporting & watched state

    func report(session: ServerSession, playback: ServerPlaybackSession, event: ServerPlaybackEvent) async {
        let path: String
        switch event.type {
        case .start: path = "\(apiPath)/Sessions/Playing"
        case .progress, .pause, .resume: path = "\(apiPath)/Sessions/Playing/Progress"
        case .stop: path = "\(apiPath)/Sessions/Playing/Stopped"
        }
        var payload: [String: Any] = [
            "ItemId": playback.target.item.itemId,
            "MediaSourceId": playback.mediaSourceId,
            "PositionTicks": max(0, event.positionMs) * 10_000,
            "IsPaused": event.isPaused,
            "PlayMethod": playback.playMethod.rawValue
        ]
        if let sid = playback.playSessionId { payload["PlaySessionId"] = sid }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        _ = try? await execute(method: "POST", baseUrl: session.connection.address, path: path, token: session.token, body: body)
    }

    func setPlayed(session: ServerSession, itemId: String, played: Bool) async throws {
        let (path, query) = playedEndpoint(userId: session.connection.remoteUserId, itemId: itemId)
        _ = try await execute(
            method: played ? "POST" : "DELETE",
            baseUrl: session.connection.address,
            path: path,
            token: session.token,
            query: query
        )
    }

    // MARK: - External ID / Title matching

    func lookupTitle(
        session: ServerSession,
        library: ServerLibrary,
        query titleQuery: ServerTitleQuery
    ) async throws -> [ServerIndexEntry] {
        var (path, query) = itemsEndpoint(userId: session.connection.remoteUserId)
        query["ParentId"] = library.id
        query["Recursive"] = "true"
        query["Fields"] = "ProviderIds,ProductionYear"
        query["Limit"] = "25"
        switch library.kind {
        case .movie: query["IncludeItemTypes"] = "Movie"
        case .series: query["IncludeItemTypes"] = "Series"
        case .mixed: query["IncludeItemTypes"] = "Movie,Series"
        case .collection: return []
        }

        if flavor == .emby {
            let parts = [
                titleQuery.ids["imdb"].map { "imdb.\($0)" },
                titleQuery.ids["tmdb"].map { "tmdb.\($0)" },
                titleQuery.ids["tvdb"].map { "tvdb.\($0)" }
            ].compactMap { $0 }
            if !parts.isEmpty {
                query["AnyProviderIdEquals"] = parts.joined(separator: ",")
            } else if let name = titleQuery.name?.nilIfBlank {
                query["SearchTerm"] = name
            } else {
                return []
            }
        } else {
            guard let name = titleQuery.name?.nilIfBlank else { return [] }
            query["SearchTerm"] = name
        }

        let data = try await execute(method: "GET", baseUrl: session.connection.address, path: path, token: session.token, query: query)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let rows = obj["Items"] as? [[String: Any]] ?? []
        return rows.compactMap { row -> ServerIndexEntry? in
            guard let id = (row["Id"] as? String)?.nilIfBlank else { return nil }
            return ServerIndexEntry(
                itemId: id,
                ids: extractProviderIds(row["ProviderIds"] as? [String: Any]),
                year: row["ProductionYear"] as? Int,
                title: row["Name"] as? String
            )
        }
    }

    func findEpisode(session: ServerSession, seriesItemId: String, season: Int, episode: Int) async throws -> String? {
        let data = try await execute(
            method: "GET",
            baseUrl: session.connection.address,
            path: "\(apiPath)/Shows/\(encodeSegment(seriesItemId))/Episodes",
            token: session.token,
            query: ["UserId": session.connection.remoteUserId]
        )
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let rows = obj["Items"] as? [[String: Any]] ?? []
        return rows.first(where: {
            ($0["ParentIndexNumber"] as? Int) == season && ($0["IndexNumber"] as? Int) == episode
        })?["Id"] as? String
    }

    // MARK: - Helpers

    private func playbackInfo(session: ServerSession, itemId: String) async throws -> [String: Any] {
        let body = try JSONSerialization.data(withJSONObject: [
            "UserId": session.connection.remoteUserId,
            "AutoOpenLiveStream": false
        ])
        let data = try await execute(
            method: "POST",
            baseUrl: session.connection.address,
            path: "\(apiPath)/Items/\(encodeSegment(itemId))/PlaybackInfo",
            token: session.token,
            query: ["UserId": session.connection.remoteUserId],
            body: body
        )
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func mapTitle(_ row: [String: Any], session: ServerSession) -> ServerTitle? {
        guard let itemId = (row["Id"] as? String)?.nilIfBlank,
              let name = (row["Name"] as? String)?.nilIfBlank else { return nil }
        let typeStr = (row["Type"] as? String)?.lowercased() ?? "movie"
        let contentType: ContentType = typeStr == "series" ? .series : .movie
        let rawType = contentType == .series ? "series" : "movie"
        let ref = ServerItemRef(connectionId: session.connection.id, itemId: itemId)
        let externalIds = extractProviderIds(row["ProviderIds"] as? [String: Any])
        let preview = MetaPreview(
            id: ref.encode(),
            type: contentType,
            rawType: rawType,
            name: name,
            poster: imageURL(session: session, itemId: itemId, kind: "Primary", maxWidth: 480),
            background: imageURL(session: session, itemId: itemId, kind: "Backdrop", maxWidth: 1280),
            logo: imageURL(session: session, itemId: itemId, kind: "Logo", maxWidth: 600),
            description: (row["Overview"] as? String)?.nilIfBlank,
            releaseInfo: (row["ProductionYear"] as? Int).map(String.init),
            imdbRating: (row["CommunityRating"] as? Double).map(Float.init),
            genres: row["Genres"] as? [String] ?? []
        )
        return ServerTitle(preview: preview, externalIds: externalIds)
    }

    private func parseUserData(
        _ row: [String: Any],
        videoId: String,
        season: Int?,
        episode: Int?,
        title: String?
    ) -> ServerUserState? {
        guard let userData = row["UserData"] as? [String: Any] else { return nil }
        let played = (userData["Played"] as? Bool) ?? false
        let positionTicks = (userData["PlaybackPositionTicks"] as? Int64) ?? 0
        let durationTicks = (row["RunTimeTicks"] as? Int64) ?? 0
        guard played || positionTicks > 0 else { return nil }
        return ServerUserState(
            videoId: videoId,
            positionMs: positionTicks / 10_000,
            durationMs: durationTicks / 10_000,
            played: played,
            lastPlayedEpochMs: nil,
            season: season,
            episode: episode,
            title: title
        )
    }

    private func extractProviderIds(_ dict: [String: Any]?) -> [String: String] {
        guard let dict else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in dict {
            let key = k.lowercased()
            if ["imdb", "tmdb", "tvdb"].contains(key), let str = (v as? String)?.nilIfBlank {
                out[key] = str
            }
        }
        return out
    }

    private func imageURL(session: ServerSession, itemId: String, kind: String, maxWidth: Int) -> String {
        buildURL(
            baseUrl: session.connection.address,
            path: "\(apiPath)/Items/\(encodeSegment(itemId))/Images/\(kind)",
            query: ["maxWidth": String(maxWidth), "quality": "90", "api_key": session.token]
        )
    }

    private func viewsEndpoint(userId: String) -> (String, [String: String]) {
        flavor == .jellyfin
            ? ("/UserViews", ["userId": userId])
            : ("\(apiPath)/Users/\(encodeSegment(userId))/Views", [:])
    }

    private func itemsEndpoint(userId: String) -> (String, [String: String]) {
        flavor == .jellyfin
            ? ("/Items", ["userId": userId])
            : ("\(apiPath)/Users/\(encodeSegment(userId))/Items", [:])
    }

    private func itemEndpoint(userId: String, itemId: String) -> (String, [String: String]) {
        flavor == .jellyfin
            ? ("/Items/\(encodeSegment(itemId))", ["userId": userId])
            : ("\(apiPath)/Users/\(encodeSegment(userId))/Items/\(encodeSegment(itemId))", [:])
    }

    private func playedEndpoint(userId: String, itemId: String) -> (String, [String: String]) {
        flavor == .jellyfin
            ? ("/UserPlayedItems/\(encodeSegment(itemId))", ["userId": userId])
            : ("\(apiPath)/Users/\(encodeSegment(userId))/PlayedItems/\(encodeSegment(itemId))", [:])
    }

    func authorizationHeaderValue(token: String?) -> String {
        var header = "MediaBrowser Client=\"Nuvio\", Device=\"Apple TV\", DeviceId=\"\(mediaServerDeviceId())\", Version=\"\(appVersion)\""
        if let token, !token.isEmpty {
            header += ", Token=\"\(token)\""
        }
        return header
    }

    private func execute(
        method: String,
        baseUrl: String,
        path: String,
        token: String?,
        query: [String: String] = [:],
        body: Data? = nil
    ) async throws -> Data {
        let urlStr = buildURL(baseUrl: baseUrl, path: path, query: query)
        guard let url = URL(string: urlStr) else { throw ServerException(.notFound) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(authorizationHeaderValue(token: token), forHTTPHeaderField: authHeaderName)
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

    private func encodeSegment(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }
}
