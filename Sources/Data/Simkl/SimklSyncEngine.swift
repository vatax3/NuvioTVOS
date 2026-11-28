import Foundation

/// The reads a stored Simkl account is kept current with — upstream's `SimklSyncRemote`.
protocol SimklSyncRemote: Sendable {
    func activities() async throws -> SimklActivities
    func allItems(_ request: SimklAllItemsRequest) async throws -> SimklAllItems
    /// The account's rewatch sessions, shows and anime. A separate read on purpose: a session comes
    /// back as a sidecar row beside the canonical one, so mixing it into the library would replace
    /// the canonical watch position with rewatch progress.
    func rewatchSessions(dateFrom: String?) async throws -> [SimklSyncEntry]
}

enum SimklAllItemsRequest: Equatable, Sendable {
    /// One type, everything, for the first sync.
    case bootstrap(SimklMediaType)
    /// What changed since the watermark.
    case changes(dateFrom: String)
    /// Every item's ids and nothing else, to find what was removed.
    case currentIds
}

/// `SimklSyncSnapshot`: what this device knows of the account. The library rows are what the
/// prior-watch lookup reads; the sessions and runs are what rewatches read. Upstream also mirrors
/// `/sync/playback` here; that stays with `RemoteProgressService` in this app.
struct SimklSyncSnapshot: Codable, Equatable, Sendable {
    var isInitialized = false
    var watermark: String?
    var activities: SimklActivities?
    var entries: [SimklSyncEntry] = []
    var rewatchRuns: [RewatchRunPosition] = []
    /// The sessions the runs were derived from, so a change of mode re-derives without a read.
    var rewatchSessions: [SimklSyncEntry] = []
    /// Whether the sessions were read whole, so a later read may take the delta.
    var rewatchSessionsComplete = false
    var lastSyncedAt: Date?
}

/// Upstream's `SimklSyncEngine` (1.2.0-beta.4).
struct SimklSyncEngine: Sendable {
    let remote: SimklSyncRemote
    let mode: SimklRewatchMode
    let accountType: String?
    var now: @Sendable () -> Date = { Date() }

    func synchronize(_ current: SimklSyncSnapshot) async throws -> SimklSyncSnapshot {
        guard current.isInitialized else { return try await initialSync() }

        let activities = try await remote.activities()
        // Sessions never read are completed even when nothing else changed: the first sync after
        // the mode was turned on must not wait for the next activity to fill in the row.
        let needsRewatchRead = activities.all == current.watermark && !current.rewatchSessionsComplete
            && mode != .off && SimklRewatchPolicy.isPlanEligible(accountType)
        if activities.all == current.watermark, !needsRewatchRead {
            var unchanged = current
            unchanged.activities = activities
            return unchanged
        }
        guard let watermark = current.watermark else { return try await initialSync() }

        var entries = current.entries
        if Self.listsChanged(current.activities, activities) {
            entries = Self.merge(entries, delta: try await remote.allItems(.changes(dateFrom: watermark)))
        }
        if Self.removalsChanged(current.activities, activities) {
            entries = Self.reconcileRemoved(entries, authoritative: try await remote.allItems(.currentIds))
        }
        // A session is opened or closed by a watch of a show or an anime, so a sync whose changes
        // sit only in movies cannot have moved one.
        let rewatch: SimklRewatchRead
        if needsRewatchRead || !current.rewatchSessionsComplete || Self.rewatchDomainsChanged(current.activities, activities) {
            rewatch = await readRewatchRuns(current)
        } else {
            rewatch = SimklRewatchRead(runs: current.rewatchRuns, sessions: current.rewatchSessions, complete: current.rewatchSessionsComplete)
        }
        return SimklSyncSnapshot(
            isInitialized: true,
            watermark: activities.all,
            activities: activities,
            entries: entries,
            rewatchRuns: rewatch.runs,
            rewatchSessions: rewatch.sessions,
            rewatchSessionsComplete: rewatch.complete,
            lastSyncedAt: now()
        )
    }

    private func initialSync() async throws -> SimklSyncSnapshot {
        // The activities before the pulls: a change landing during the pull is then older than the
        // watermark and is picked up by the next delta, instead of stamped after it and skipped.
        let activities = try await remote.activities()
        var entries: [SimklSyncEntry] = []
        for type in SimklMediaType.allCases {
            entries += try await remote.allItems(.bootstrap(type)).entries(for: type)
        }
        var seen = Set<String>()
        entries = entries.filter { $0.stableKey.map { seen.insert($0).inserted } ?? true }
        let rewatch = await readRewatchRuns(nil)
        return SimklSyncSnapshot(
            isInitialized: true,
            watermark: activities.all,
            activities: activities,
            entries: entries,
            rewatchRuns: rewatch.runs,
            rewatchSessions: rewatch.sessions,
            rewatchSessionsComplete: rewatch.complete,
            lastSyncedAt: now()
        )
    }

    struct SimklRewatchRead: Equatable {
        var runs: [RewatchRunPosition]
        var sessions: [SimklSyncEntry]
        var complete: Bool
    }

    /// `readRewatchRuns`. Skipped while rewatches cannot be recorded. A skip drops the stored runs
    /// only for a known and final reason — the mode is off, or the plan loaded and cannot hold
    /// sessions; a plan not loaded yet keeps them, so a cold start does not blank the row. A failed
    /// read keeps what the previous sync found and forces one whole read next time.
    func readRewatchRuns(_ current: SimklSyncSnapshot?) async -> SimklRewatchRead {
        guard mode != .off, SimklRewatchPolicy.isPlanEligible(accountType) else {
            if mode == .off || accountType != nil { return SimklRewatchRead(runs: [], sessions: [], complete: false) }
            return SimklRewatchRead(
                runs: current?.rewatchRuns ?? [], sessions: current?.rewatchSessions ?? [],
                complete: current?.rewatchSessionsComplete ?? false
            )
        }
        // A delta only once the stored sessions are the whole set; the feature's own first read is
        // the one read Simkl's guide allows without `date_from`.
        let dateFrom = current.flatMap { $0.rewatchSessionsComplete ? $0.watermark : nil }
        do {
            let sessions = SimklRewatchRuns.merge(
                read: try await remote.rewatchSessions(dateFrom: dateFrom),
                stored: current?.rewatchSessions ?? []
            )
            return SimklRewatchRead(runs: SimklRewatchRuns.derive(from: sessions), sessions: sessions, complete: true)
        } catch {
            return SimklRewatchRead(runs: current?.rewatchRuns ?? [], sessions: current?.rewatchSessions ?? [], complete: false)
        }
    }

    // MARK: Library rows

    /// `mergeSimklDelta`: a delta row replaces the stored row with its key, and any other row of
    /// the same type that names the same item.
    static func merge(_ current: [SimklSyncEntry], delta: SimklAllItems) -> [SimklSyncEntry] {
        var merged: [String: SimklSyncEntry] = [:]
        for entry in current { if let key = entry.stableKey { merged[key] = entry } }
        var deltaEntries: [SimklSyncEntry] = []
        for type in delta.presentTypes {
            for entry in delta.entries(for: type) {
                if let key = entry.stableKey { merged[key] = entry }
                deltaEntries.append(entry)
            }
        }
        for entry in deltaEntries {
            guard let media = entry.media else { continue }
            merged = merged.filter { key, existing in
                key == entry.stableKey || existing.mediaType != entry.mediaType || existing.media?.matches(media) != true
            }
        }
        return sorted(Array(merged.values))
    }

    /// `reconcileRemovedSimklEntries`: only what the account still lists stays.
    static func reconcileRemoved(_ current: [SimklSyncEntry], authoritative: SimklAllItems) -> [SimklSyncEntry] {
        let allowed = Set(SimklMediaType.allCases.flatMap { authoritative.entries(for: $0).compactMap(\.stableKey) })
        return sorted(current.filter { allowed.contains($0.stableKey ?? "") })
    }

    private static func sorted(_ entries: [SimklSyncEntry]) -> [SimklSyncEntry] {
        let order = Dictionary(uniqueKeysWithValues: SimklMediaType.allCases.enumerated().map { ($1, $0) })
        return entries.sorted {
            (order[$0.mediaType] ?? 0, ($0.media?.title ?? "").lowercased(), $0.stableKey ?? "")
                < (order[$1.mediaType] ?? 0, ($1.media?.title ?? "").lowercased(), $1.stableKey ?? "")
        }
    }

    private static func listsChanged(_ previous: SimklActivities?, _ current: SimklActivities) -> Bool {
        guard let previous else { return true }
        return SimklMediaType.allCases.contains { current.domain($0).listsChanged(from: previous.domain($0)) }
    }

    private static func removalsChanged(_ previous: SimklActivities?, _ current: SimklActivities) -> Bool {
        guard let previous else { return true }
        return SimklMediaType.allCases.contains { previous.domain($0).removedFromList != current.domain($0).removedFromList }
    }

    private static func rewatchDomainsChanged(_ previous: SimklActivities?, _ current: SimklActivities) -> Bool {
        guard let previous else { return true }
        return previous.tvShows != current.tvShows || previous.anime != current.anime
    }
}

/// The live reads, against `api.simkl.com` — upstream's `SimklApiSyncRemote`, with its query
/// parameters as they are.
struct SimklAPISyncRemote: SimklSyncRemote {
    let clientId: String
    let token: String

    private var headers: [String: String] {
        ["simkl-api-key": clientId, "Authorization": "Bearer \(token)", "Content-Type": "application/json"]
    }

    func activities() async throws -> SimklActivities {
        try await get("/sync/activities", query: [])
    }

    func allItems(_ request: SimklAllItemsRequest) async throws -> SimklAllItems {
        let full = [
            ("extended", "full_anime_seasons"), ("episode_watched_at", "yes"), ("episode_tvdb_id", "yes"),
            ("include_all_episodes", "yes"), ("language", "en"),
        ]
        switch request {
        case .bootstrap(let type):
            return try await get("/sync/all-items/\(type.rawValue)", query: full)
        case .changes(let dateFrom):
            return try await get("/sync/all-items", query: [("date_from", dateFrom)] + full)
        case .currentIds:
            return try await get("/sync/all-items", query: [("extended", "simkl_ids_only")])
        }
    }

    /// Shows and anime: a movie session carries no episodes, so it never becomes a run. Never
    /// `include_all_episodes`: a session must list only what it rewatched.
    func rewatchSessions(dateFrom: String?) async throws -> [SimklSyncEntry] {
        var out: [SimklSyncEntry] = []
        for type in [SimklMediaType.shows, .anime] {
            var query = [
                ("extended", "full_anime_seasons"), ("episode_tvdb_id", "yes"), ("allow_rewatch", "yes"),
                ("episode_watched_at", "yes"), ("language", "en"),
            ]
            if let dateFrom { query.append(("date_from", dateFrom)) }
            let items: SimklAllItems = try await get("/sync/all-items/\(type.rawValue)", query: query)
            out += items.entries(for: type)
        }
        return out
    }

    static func url(_ path: String, query: [(String, String)]) -> String {
        var components = URLComponents(string: "https://api.simkl.com\(path)")!
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return components.url!.absoluteString
    }

    private func get<T: Decodable>(_ path: String, query: [(String, String)]) async throws -> T {
        try await IntegrationHTTP.get(Self.url(path, query: query), headers: headers, as: T.self)
    }
}
