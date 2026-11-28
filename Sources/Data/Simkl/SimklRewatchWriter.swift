import Foundation

/// The history writes rewatches add — upstream's `SimklRewatchWriter`, `closeRewatchSession`,
/// `removeRewatchFromHistory` and the rewatch half of `buildSimklHistoryMutationBody`
/// (1.2.0-beta.4). The bodies are their bytes; a round-trip test pins each.
struct SimklRewatchWriter: Sendable {
    let clientId: String
    let token: String

    /// One item of a `/sync/history` write. `is_rewatch` and `rewatch_id` sit on the show or movie
    /// entry, never on the episode; `is_rewatch` is left out unless true.
    struct Item: Encodable, Equatable {
        struct Episode: Encodable, Equatable { var number: Int }
        struct Season: Encodable, Equatable { var number: Int; var episodes: [Episode] }

        var title: String?
        var year: Int?
        var ids: [String: String]?
        var seasons: [Season]?
        var episodes: [Episode]?
        var useTvdbAnimeSeasons: Bool?
        var isRewatch: Bool?
        var rewatchId: Int64?
        var rewatchStatus: String?

        private enum CodingKeys: String, CodingKey {
            case title, year, ids, seasons, episodes
            case useTvdbAnimeSeasons = "use_tvdb_anime_seasons"
            case isRewatch = "is_rewatch"
            case rewatchId = "rewatch_id"
            case rewatchStatus = "rewatch_status"
        }
    }

    struct Body: Encodable, Equatable {
        var movies: [Item]?
        var shows: [Item]?
    }

    /// The item a mark or a removal names: the series' ids, and the episode in Simkl's addressing
    /// (`SimklAnimeAddressing`, which an anime season needs).
    static func item(media: SimklSyncMedia, season: Int?, episode: Int?, videoId: String?) -> Item {
        var item = Item(title: media.title?.nilIfBlank, year: media.year, ids: media.ids.isEmpty ? nil : media.ids)
        guard season != nil || episode != nil || videoId != nil else { return item }
        let resolved = SimklAnimeAddressing.resolve(videoId: videoId, ids: media.ids, season: season, episode: episode)
        item.ids = resolved.ids.isEmpty ? nil : resolved.ids
        if let season = resolved.season {
            item.seasons = [Item.Season(number: season, episodes: [.init(number: resolved.episode)])]
            item.useTvdbAnimeSeasons = true
        } else {
            item.episodes = [Item.Episode(number: resolved.episode)]
        }
        return item
    }

    /// `buildSimklRewatchCloseBody`: names the session and the state it moves to, and carries no
    /// watch. `is_rewatch: true` is what makes Simkl read it through its rewatch logic at all;
    /// without it the same body is a plain history write and the session is left alone.
    static func closeBody(media: SimklSyncMedia, rewatchId: Int64) -> Body {
        Body(shows: [Item(
            title: media.title?.nilIfBlank, year: media.year, ids: media.ids.isEmpty ? nil : media.ids,
            isRewatch: true, rewatchId: rewatchId, rewatchStatus: SimklRewatchStatus.closed.rawValue
        )])
    }

    /// `buildSimklRewatchRemovalBody`: the episode with the session it was rewatched in, and no
    /// `is_rewatch` — a removal without the id would take the canonical watch instead.
    static func removalBody(_ item: Item, rewatchId: Int64, isMovie: Bool) -> Body {
        var item = item
        item.rewatchId = rewatchId
        return isMovie ? Body(movies: [item]) : Body(shows: [item])
    }

    /// A mark recorded as a repeat, pinned to the session it continues when the account runs one.
    static func markBody(_ item: Item, rewatchId: Int64?, isMovie: Bool) -> Body {
        var item = item
        item.isRewatch = true
        item.rewatchId = rewatchId
        return isMovie ? Body(movies: [item]) : Body(shows: [item])
    }

    /// What a history write answered: the added count, and the session it was booked in.
    struct HistoryAnswer: Equatable, Sendable {
        var addedCount: Int
        var rewatchId: Int64?
        var rewatchStatus: String?

        var recordedRewatch: Bool { SimklRewatchPolicy.historyRewatchWasRecorded(status: rewatchStatus, addedCount: addedCount) }
    }

    /// `added.episodes` (or movies) and the first `added.statuses[].response`, whose `rewatch_id`
    /// is a string or a number.
    static func historyAnswer(_ data: Data) -> HistoryAnswer {
        let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let added = payload["added"] as? [String: Any] ?? [:]
        let count = ((added["episodes"] as? NSNumber)?.intValue ?? 0) + ((added["movies"] as? NSNumber)?.intValue ?? 0)
        let response = ((added["statuses"] as? [[String: Any]])?.first?["response"]) as? [String: Any]
        let id: Int64? = {
            if let number = response?["rewatch_id"] as? NSNumber { return number.int64Value }
            return (response?["rewatch_id"] as? String).flatMap { Int64($0) }
        }()
        return HistoryAnswer(addedCount: count, rewatchId: id, rewatchStatus: (response?["rewatch_status"] as? String)?.nilIfBlank)
    }

    // MARK: Calls

    private var headers: [String: String] {
        ["simkl-api-key": clientId, "Authorization": "Bearer \(token)", "Content-Type": "application/json"]
    }

    /// `closeRewatchSession`: a success, or a 409 the account answers an already-closed one with.
    func close(media: SimklSyncMedia, rewatchId: Int64) async -> Bool {
        guard let answer = try? await IntegrationHTTP.postJSONRaw(
            "https://api.simkl.com/sync/history?allow_rewatch=yes", headers: headers,
            json: Self.closeBody(media: media, rewatchId: rewatchId)
        ) else { return false }
        return (200..<300).contains(answer.status) || answer.status == 409
    }

    /// A mark of a repeat: `allow_rewatch=yes`, or Simkl records the add as nothing. A 409 is the
    /// same answer a stop gets for a session that opened.
    func mark(_ body: Body) async -> HistoryAnswer? {
        guard let answer = try? await IntegrationHTTP.postJSONRaw(
            "https://api.simkl.com/sync/history?allow_rewatch=yes", headers: headers, json: body
        ), (200..<300).contains(answer.status) || answer.status == 409 else { return nil }
        return Self.historyAnswer(answer.data)
    }

    func remove(_ body: Body) async -> Bool {
        guard let answer = try? await IntegrationHTTP.postJSONRaw(
            "https://api.simkl.com/sync/history/remove", headers: headers, json: body
        ) else { return false }
        return (200..<300).contains(answer.status)
    }

    /// `readRewatchSessionsUntilSettled`: Simkl publishes a session some time after the write, so
    /// the sessions are read back on upstream's delays until `settled` says the write shows.
    static func readUntilSettled(
        delays: [Duration] = SimklRewatchPolicy.sessionReadDelays,
        read: () async -> [SimklSyncEntry]?,
        settled: ([SimklSyncEntry]) -> Bool,
        adopt: ([SimklSyncEntry]) -> Void
    ) async {
        for delay in delays {
            try? await Task.sleep(for: delay)
            guard let sessions = await read() else { continue }
            adopt(sessions)
            if settled(sessions) { return }
        }
    }
}
