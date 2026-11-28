import Foundation
import Observation
import os

/// This profile's stored copy of its Simkl account — upstream's `SimklSyncRepository` and
/// `SimklSyncStorage` (1.2.0-beta.4), the part rewatches need.
///
/// Two tiers, because tvOS keeps only `UserDefaults` for sure. The library mirror is large and
/// rebuilt from the account by one sync, so it lives in purgeable Caches (`simkl-sync-snapshot.json`).
/// The rewatch runs and the running sessions they come from are what Continue Watching draws at
/// launch, before any sync, so they also go to the durable tier (`simkl-rewatch.json`), trimmed to a
/// byte budget. Both are tied to the account they were read from and dropped on sign-out. Upstream
/// keeps the whole snapshot in DataStore; the split is this app's.
@Observable
@MainActor
final class SimklAccountStore {
    private(set) var snapshot = SimklSyncSnapshot()
    private(set) var isSyncing = false

    @ObservationIgnored private var accountKey: String?
    @ObservationIgnored private var lastSync: Date?
    @ObservationIgnored private let mirrorFile: JSONFileStore<Mirror>
    @ObservationIgnored private let durableFile: JSONFileStore<Durable>
    @ObservationIgnored private let log = Logger(subsystem: "com.nuvio.tvos", category: "SimklAccount")

    /// The same floor as the remote resume points: a sync spends Simkl's rate limit.
    static let minimumInterval: TimeInterval = 120

    struct Mirror: Codable {
        var accountKey: String
        var snapshot: SimklSyncSnapshot
    }

    struct Durable: Codable, Equatable {
        var accountKey: String
        var watermark: String?
        var rewatchRuns: [RewatchRunPosition]
        var rewatchSessions: [SimklSyncEntry]
        var rewatchSessionsComplete: Bool
    }

    init(
        mirrorFile: JSONFileStore<Mirror> = JSONFileStore(filename: "simkl-sync-snapshot.json"),
        durableFile: JSONFileStore<Durable> = JSONFileStore(filename: "simkl-rewatch.json", durability: .critical)
    ) {
        self.mirrorFile = mirrorFile
        self.durableFile = durableFile
        if let mirror = mirrorFile.load() {
            accountKey = mirror.accountKey
            snapshot = mirror.snapshot
        } else if let durable = durableFile.load() {
            // The mirror was reclaimed: the runs survive, and the next sync rebuilds the rest.
            accountKey = durable.accountKey
            snapshot.rewatchRuns = durable.rewatchRuns
            snapshot.rewatchSessions = durable.rewatchSessions
        }
    }

    /// The runs Continue Watching and Details follow: none while rewatches are off. A run a mark just
    /// advanced replaces the account's until the account catches up (`mergeOptimisticRewatchRuns`).
    func runs(mode: SimklRewatchMode) -> [RewatchRunPosition] {
        guard mode != .off else { return [] }
        let now = Date()
        let optimistic = optimisticRuns.filter { $0.value.until > now }.mapValues(\.run)
        return Self.merge(account: snapshot.rewatchRuns, optimistic: optimistic)
    }

    /// Optimistic runs, each held for `optimisticHold` at most.
    private(set) var optimisticRuns: [String: (run: RewatchRunPosition, until: Date)] = [:]
    static let optimisticHold: TimeInterval = 30

    /// A Continue Watching mark of the run's episode moves the run on at once, so the row offers the
    /// following one before the account has published the write.
    func advanceOptimistically(_ run: RewatchRunPosition, toSeason season: Int, episode: Int) {
        var next = run
        next.seasonNumber = season
        next.episodeNumber = episode
        next.markedAt = Date()
        optimisticRuns[run.contentId] = (next, Date().addingTimeInterval(Self.optimisticHold))
    }

    /// `mergeOptimisticRewatchRuns`.
    static func merge(account: [RewatchRunPosition], optimistic: [String: RewatchRunPosition]) -> [RewatchRunPosition] {
        guard !optimistic.isEmpty else { return account }
        let ids = Set(account.map(\.contentId))
        return (account.map { optimistic[$0.contentId] ?? $0 } + optimistic.values.filter { !ids.contains($0.contentId) })
            .sorted { $0.markedAt > $1.markedAt }
    }

    /// `accountCaughtUpWithOptimisticRun`: the account's run reached the marked episode or moved
    /// past it, in season-then-episode order, or runs the series no more.
    static func accountCaughtUp(_ account: [RewatchRunPosition], with optimistic: RewatchRunPosition) -> Bool {
        guard let run = account.first(where: { $0.matches(optimistic.contentId) }) else { return true }
        return (run.seasonNumber, run.episodeNumber) >= (optimistic.seasonNumber, optimistic.episodeNumber)
    }

    /// Syncs with the account when rewatches are on and the last sync is old enough.
    func refresh(tracking: TrackingSettingsStore, force: Bool = false) async {
        guard tracking.isSimklAuthenticated, !tracking.simklClientId.isEmpty, !tracking.simklAccessToken.isEmpty else { return }
        let mode = tracking.simklRewatchMode
        guard mode != .off || !snapshot.rewatchRuns.isEmpty else { return }
        guard !isSyncing else { return }
        if !force, let lastSync, Date().timeIntervalSince(lastSync) < Self.minimumInterval { return }
        isSyncing = true
        defer { isSyncing = false }
        lastSync = Date()

        let clientId = tracking.simklClientId
        let token = tracking.simklAccessToken
        if SimklRewatchPolicy.shouldLoadPlan(mode: mode, isAuthenticated: true, accountType: tracking.simklAccountType),
           let settings = await SimklClient.shared.accountSettings(clientId: clientId, token: token) {
            tracking.simklAccountType = settings.accountType ?? SimklRewatchPolicy.freePlan
        }
        let key = tracking.simklUsername.nilIfBlank ?? clientId
        if key != accountKey { forget(); accountKey = key }

        let engine = SimklSyncEngine(
            remote: SimklAPISyncRemote(clientId: clientId, token: token),
            mode: mode,
            accountType: tracking.simklAccountType
        )
        do {
            adopt(try await engine.synchronize(snapshot))
        } catch {
            log.error("Simkl sync failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Takes a newer snapshot and saves it in both tiers.
    func adopt(_ next: SimklSyncSnapshot) {
        optimisticRuns = optimisticRuns.filter { !Self.accountCaughtUp(next.rewatchRuns, with: $0.value.run) }
        guard next != snapshot else { return }
        snapshot = next
        guard let accountKey else { return }
        mirrorFile.save(Mirror(accountKey: accountKey, snapshot: next))
        durableFile.save(Self.fitting(Durable(
            accountKey: accountKey,
            watermark: next.watermark,
            rewatchRuns: next.rewatchRuns,
            rewatchSessions: next.rewatchSessions,
            rewatchSessionsComplete: next.rewatchSessionsComplete
        )))
    }

    /// A read of the sessions the writer made after a write, merged in and re-derived.
    func adoptRewatchSessions(_ read: [SimklSyncEntry]) {
        var next = snapshot
        next.rewatchSessions = SimklRewatchRuns.merge(read: read, stored: snapshot.rewatchSessions)
        next.rewatchRuns = SimklRewatchRuns.derive(from: next.rewatchSessions)
        adopt(next)
    }

    /// Sign-out, or another account: nothing read from the old one is kept.
    func reset() {
        forget()
        accountKey = nil
    }

    private func forget() {
        optimisticRuns = [:]
        snapshot = SimklSyncSnapshot()
        lastSync = nil
        mirrorFile.delete()
        durableFile.delete()
    }

    // MARK: Budget

    /// Under `JSONFileStore`'s durable budget with room for the library beside it. A Simkl account
    /// with more running sessions than this is not one anybody has; the trim is there so a strange
    /// one cannot push the durable tier over.
    static let durableByteBudget = 48 * 1024

    /// Drops the oldest sessions until it fits, and marks the set incomplete, which makes the next
    /// sync read the sessions whole.
    static func fitting(_ durable: Durable) -> Durable {
        func size(_ value: Durable) -> Int { (try? JSONEncoder().encode(value).count) ?? .max }
        guard size(durable) > durableByteBudget else { return durable }
        let newestFirst = durable.rewatchSessions.sorted {
            (SimklTime.parse($0.lastWatchedAt) ?? .distantPast) > (SimklTime.parse($1.lastWatchedAt) ?? .distantPast)
        }
        func trimmed(to count: Int) -> Durable {
            var value = durable
            value.rewatchSessionsComplete = false
            value.rewatchSessions = Array(newestFirst.prefix(count))
            value.rewatchRuns = SimklRewatchRuns.derive(from: value.rewatchSessions)
            return value
        }
        // Binary search on how many of the newest sessions fit: re-encoding after every removal
        // is quadratic, and this runs on the main actor.
        var low = 0
        var high = newestFirst.count
        while low < high {
            let middle = (low + high + 1) / 2
            if size(trimmed(to: middle)) <= durableByteBudget { low = middle } else { high = middle - 1 }
        }
        return trimmed(to: low)
    }
}
