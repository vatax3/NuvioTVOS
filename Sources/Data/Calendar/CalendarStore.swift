import Foundation
import Observation

/// Upstream's `CalendarRepository` (1.2.0-beta.5): the followed series' schedules for the active
/// account and profile, refreshed from the addons on upstream's schedule and synced through the
/// two RPCs their app uses, `sync_pull_calendar_series` and `sync_push_calendar_series`.
///
/// Stored per scope — `<user>_p<profile>` signed in, `local_p<profile>` signed out — in the
/// purgeable tier: every row can be fetched again from the addons or pulled from the account, so
/// a system reclaim costs a refresh, not data.
@Observable
@MainActor
final class CalendarStore {
    static let fetchConcurrency = 3
    static let fetchBatchSize = 6
    static let pushBatchSize = 100

    private(set) var snapshot = CalendarSnapshot()
    private(set) var scopeKey: String?
    private(set) var isRefreshing = false
    /// Counts finished refreshes, so a screen can tell "nothing yet" from "nothing at all".
    private(set) var completedRefreshes = 0

    @ObservationIgnored private var pendingAll = false
    @ObservationIgnored private var pendingIds = Set<String>()
    @ObservationIgnored private var worker: Task<Void, Never>?

    /// Everything a refresh reads, gathered by the caller from the environment.
    struct Context {
        var scope: Scope
        var targets: [CalendarTarget]
        var addons: AddonStore
        var client: StremioClient = .shared
    }

    struct Scope: Equatable {
        var key: String
        /// The backend profile index, when signed in; nil syncs nothing.
        var remoteProfileId: Int?
    }

    // MARK: Reading

    private static func file(_ key: String) -> JSONFileStore<CalendarSnapshot> {
        let safe = key.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        return JSONFileStore(filename: "calendar/\(safe).json", scope: .global, durability: .purgeable)
    }

    /// Loads the scope's snapshot when the account or profile changed.
    func activate(_ scope: Scope) {
        guard scope.key != scopeKey else { return }
        scopeKey = scope.key
        snapshot = Self.file(scope.key).load() ?? CalendarSnapshot()
    }

    /// The followed series that have a schedule, in follow order.
    func series(for targets: [CalendarTarget]) -> [CalendarSeries] {
        let byId = Dictionary(snapshot.series.map { ($0.contentId, $0) }, uniquingKeysWith: { a, _ in a })
        return targets.compactMap { byId[$0.contentId] }
    }

    /// Series with an episode still to air, which the target cap must not drop.
    var upcomingIds: Set<String> {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        return Set(snapshot.series.filter { series in
            series.episodes.contains { (CalendarPolicy.millis($0.released) ?? 0) > now }
        }.map(\.contentId))
    }

    /// Premiere candidates whose schedule is due a look (`premiereRefreshIds`).
    func premiereRefreshIds(_ candidates: [CalendarTarget]) -> Set<String> {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let byId = Dictionary(snapshot.series.map { ($0.contentId, $0) }, uniquingKeysWith: { a, _ in a })
        return Set(candidates.filter { target in
            CalendarPremieres.needsCheck(byId[target.contentId], nowMs: now)
                && CalendarPolicy.isDue(byId[target.contentId], retryAt: snapshot.retries[target.contentId]?.retryAt, nowMs: now)
        }.map(\.contentId))
    }

    /// Clearing the Continue Watching cache checks every schedule again (bfaeb77e).
    func expireAll() {
        guard let key = scopeKey else { return }
        var copy = snapshot
        copy.series = copy.series.map { var series = $0; series.nextRefreshAt = 0; return series }
        copy.retries = [:]
        save(copy, key: key)
    }

    // MARK: Refreshing

    /// Every followed series that is due; `only` narrows it to those ids.
    func refresh(_ context: @escaping @MainActor () -> Context?, only: Set<String>? = nil) {
        if let only {
            guard !only.isEmpty else { return }
            pendingIds.formUnion(only)
        } else {
            pendingAll = true
        }
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, self.pendingAll || !self.pendingIds.isEmpty {
                let scoped: Set<String>? = self.pendingAll ? nil : self.pendingIds
                self.pendingAll = false
                self.pendingIds = []
                guard let current = context() else { break }
                await self.run(current, only: scoped)
                self.isRefreshing = false
                self.completedRefreshes += 1
            }
            self?.worker = nil
        }
    }

    private func run(_ context: Context, only: Set<String>?) async {
        activate(context.scope)
        let key = context.scope.key
        let tracked = context.targets
        var working = snapshot
        if let only {
            let byId = Dictionary(working.series.map { ($0.contentId, $0) }, uniquingKeysWith: { a, _ in a })
            let now = Self.nowMs
            let scoped = tracked.filter { only.contains($0.contentId) }
            guard scoped.contains(where: {
                CalendarPolicy.isDue(byId[$0.contentId], retryAt: working.retries[$0.contentId]?.retryAt, nowMs: now)
            }) else { return }
        }
        isRefreshing = true
        if let profileId = context.scope.remoteProfileId {
            working = await pull(working, profileId: profileId, key: key)
        }

        let started = Self.nowMs
        let byId = Dictionary(working.series.map { ($0.contentId, $0) }, uniquingKeysWith: { a, _ in a })
        let due = tracked.filter { target in
            (only == nil || only!.contains(target.contentId))
                && CalendarPolicy.isDue(byId[target.contentId], retryAt: working.retries[target.contentId]?.retryAt, nowMs: started)
        }
        var batches = due[...]
        while !batches.isEmpty {
            guard scopeKey == key, !Task.isCancelled else { return }
            let batch = Array(batches.prefix(Self.fetchBatchSize)).map { target in
                (target, context.addons.addonsProviding(resource: "meta", type: target.contentType, id: target.contentId))
            }
            batches = batches.dropFirst(Self.fetchBatchSize)
            let results = await Self.fetch(batch, client: context.client)
            working = working.withResults(results, nowMs: Self.nowMs)
            save(working, key: key)
        }

        if let profileId = context.scope.remoteProfileId, !working.pending.isEmpty {
            working = await push(working, profileId: profileId, key: key)
        }
        save(working.pruned(trackedIds: Set(tracked.map(\.contentId)), nowMs: Self.nowMs), key: key)
    }

    private func save(_ value: CalendarSnapshot, key: String) {
        guard scopeKey == key, value != snapshot else { return }
        snapshot = value
        Self.file(key).save(value)
    }

    private static var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// Three at a time, as upstream bounds it.
    private static func fetch(
        _ batch: [(CalendarTarget, [Addon])], client: StremioClient
    ) async -> [(CalendarTarget, EpisodeScheduleResult)] {
        var results: [(Int, CalendarTarget, EpisodeScheduleResult)] = []
        var iterator = batch.enumerated().makeIterator()
        await withTaskGroup(of: (Int, CalendarTarget, EpisodeScheduleResult).self) { group in
            func next() {
                guard let (index, (target, candidates)) = iterator.next() else { return }
                group.addTask { (index, target, await schedule(target, candidates: candidates, client: client)) }
            }
            for _ in 0..<fetchConcurrency { next() }
            while let result = await group.next() {
                results.append(result)
                next()
            }
        }
        return results.sorted { $0.0 < $1.0 }.map { ($0.1, $0.2) }
    }

    /// Upstream's `getEpisodeSchedule`: the first addon whose meta has a name; an empty one is
    /// passed over for the next (7d929725). Any failure makes the result a retry, not a miss.
    nonisolated static func schedule(
        _ target: CalendarTarget, candidates: [Addon], client: StremioClient
    ) async -> EpisodeScheduleResult {
        var failed = false
        for addon in candidates {
            do {
                guard let meta = try await client.fetchMeta(addon: addon, type: target.contentType, id: target.contentId),
                      !meta.name.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                return .found(scheduleFrom(meta))
            } catch is CancellationError {
                return .failed
            } catch {
                failed = true
            }
        }
        return failed ? .failed : .missing
    }

    /// `EpisodeScheduleMapper`: episodes need an id, a season above zero, an episode (or number)
    /// above zero and a release.
    nonisolated static func scheduleFrom(_ meta: Meta) -> EpisodeSchedule {
        func cleaned(_ value: String?) -> String? { value?.trimmingCharacters(in: .whitespaces).nilIfBlank }
        let episodes = meta.videos.compactMap { video -> CalendarEpisode? in
            guard let id = cleaned(video.id), let season = video.season, season > 0,
                  let number = video.episode ?? video.number, number > 0,
                  let released = cleaned(video.released) else { return nil }
            return CalendarEpisode(
                videoId: id, season: season, episode: number,
                title: cleaned(video.name) ?? cleaned(video.title),
                released: released, thumbnail: cleaned(video.thumbnail)
            )
        }
        return EpisodeSchedule(
            name: cleaned(meta.name), poster: cleaned(meta.poster),
            background: cleaned(meta.background), logo: cleaned(meta.logo), episodes: episodes
        )
    }

    // MARK: Sync

    private func pull(_ snapshot: CalendarSnapshot, profileId: Int, key: String) async -> CalendarSnapshot {
        var parameters: [String: AnyJSONValue] = ["p_profile_id": .int(profileId)]
        if let since = CalendarSnapshot.pullSince(snapshot.cursor) { parameters["p_since"] = .string(since) }
        guard let rows = try? await NuvioBackend.shared.rpc(
            "sync_pull_calendar_series", parameters: parameters, as: [Failable<CalendarRemoteSeries>].self
        ) else { return snapshot }
        let merged = snapshot.withRemote(rows.compactMap(\.value))
        save(merged, key: key)
        return merged
    }

    private func push(_ snapshot: CalendarSnapshot, profileId: Int, key: String) async -> CalendarSnapshot {
        let rows = snapshot.series.filter { snapshot.pending.contains($0.contentId) }
        do {
            for start in stride(from: 0, to: rows.count, by: Self.pushBatchSize) {
                let batch = Array(rows[start..<min(start + Self.pushBatchSize, rows.count)])
                try await NuvioBackend.shared.rpcVoid(
                    "sync_push_calendar_series", parameters: Self.pushParameters(batch, profileId: profileId)
                )
            }
        } catch {
            return snapshot
        }
        var copy = snapshot
        copy.pending = []
        save(copy, key: key)
        return copy
    }

    /// `{p_series: [...], p_profile_id: n}` — the series encoded exactly as stored.
    nonisolated static func pushParameters(_ series: [CalendarSeries], profileId: Int) throws -> [String: AnyJSONValue] {
        let data = try JSONEncoder().encode(series)
        let value = try JSONDecoder().decode(AnyJSONValue.self, from: data)
        return ["p_series": value, "p_profile_id": .int(profileId)]
    }
}
