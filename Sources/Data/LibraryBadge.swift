import Foundation
import Observation

/// Whether a poster's title is in the viewer's library, for the bookmark badge: upstream's
/// `LibraryMembershipLookup` (1.2.0-beta.6, adacacac6), provided app-wide so every poster surface
/// reads one answer.
///
/// The answer is the selected library source's, as upstream's is: the Nuvio library, the Simkl
/// account's lists without Dropped (c7052924f), Trakt's collection and watchlist, or MDBList's
/// watchlist and the viewer's own lists — never its external, liked or dynamic ones (a52660b20).
///
/// Adaptations: Trakt counts the two lists our Trakt library shows, where upstream's snapshot also
/// holds personal lists; and the Trakt and MDBList sets are fetched here, at most once a minute
/// (upstream's `cacheTtlMs`), because nothing else in the app keeps them.
@Observable
@MainActor
final class LibraryBadgeStore {
    /// Match keys of the fetched source (`matchKeys`), and which source they are for.
    private(set) var remoteKeys: Set<String> = []
    private(set) var remoteSource: LibrarySourceMode?
    @ObservationIgnored private var fetchedAt: Date?
    @ObservationIgnored private var isFetching = false
    @ObservationIgnored private var simklCache: (stamp: Date?, count: Int, keys: Set<String>)?

    static let refreshInterval: TimeInterval = 60

    /// Whether to draw the badge for `preview`. Off entirely with `show_library_badge` off.
    func contains(
        _ preview: MetaPreview,
        library: LibraryStore,
        settings: AppSettings,
        simkl: SimklAccountStore
    ) -> Bool {
        guard settings.layout.showLibraryBadge else { return false }
        switch settings.effectiveLibrarySourceMode {
        case .local:
            return library.isInLibrary(preview)
        case .simkl:
            return !Set(Self.matchKeys(preview)).isDisjoint(with: simklKeys(simkl.snapshot))
        case .trakt, .mdblist:
            guard remoteSource == settings.effectiveLibrarySourceMode else { return false }
            return !Set(Self.matchKeys(preview)).isDisjoint(with: remoteKeys)
        }
    }

    /// Fetches the Trakt or MDBList set when it is the selected source and older than a minute.
    /// The Nuvio library and Simkl need nothing fetched: both are already held app-wide.
    func refreshIfNeeded(settings: AppSettings, force: Bool = false) async {
        guard settings.layout.showLibraryBadge, !isFetching else { return }
        let source = settings.effectiveLibrarySourceMode
        guard source == .trakt || source == .mdblist else { return }
        if !force, remoteSource == source, let fetchedAt,
           Date().timeIntervalSince(fetchedAt) < Self.refreshInterval { return }
        isFetching = true
        defer { isFetching = false }

        var items: [MetaPreview] = []
        if source == .trakt {
            let tracking = settings.tracking
            guard tracking.isTraktAuthenticated, !tracking.traktClientId.isEmpty else { return }
            items = await TraktClient.shared
                .libraryLists(clientId: tracking.traktClientId, token: tracking.traktAccessToken)
                .flatMap(\.items)
        } else {
            guard let token = await MDBListSession.token(settings.tracking) else { return }
            for list in await MDBListClient.shared.lists(token: token) {
                items += await MDBListClient.shared.items(in: list, token: token)
            }
        }
        remoteKeys = Set(items.flatMap(Self.matchKeys))
        remoteSource = source
        fetchedAt = Date()
    }

    private func simklKeys(_ snapshot: SimklSyncSnapshot) -> Set<String> {
        if let cache = simklCache, cache.stamp == snapshot.lastSyncedAt, cache.count == snapshot.entries.count {
            return cache.keys
        }
        let keys = Set(Self.simklMatchKeys(snapshot.entries))
        simklCache = (snapshot.lastSyncedAt, snapshot.entries.count, keys)
        return keys
    }

    /// Every id a title can be matched by: its own, its IMDb id, and the tracker ids it carries,
    /// each as `namespace:value` (an IMDb id is bare, as content ids carry it).
    nonisolated static func matchKeys(_ preview: MetaPreview) -> [String] {
        var keys = [preview.id]
        if let imdb = preview.imdbId?.nilIfBlank { keys.append(imdb) }
        for (namespace, value) in preview.trackingIds {
            guard let value = value.nilIfBlank else { continue }
            keys.append(namespace.lowercased() == "imdb" ? value : "\(namespace.lowercased()):\(value)")
        }
        return keys
    }

    /// The Simkl account's titles, Dropped left out (c7052924f), by every id Simkl reports —
    /// which is how a MAL or Kitsu poster matches, as upstream's `membershipKey` does.
    nonisolated static func simklMatchKeys(_ entries: [SimklSyncEntry]) -> [String] {
        entries
            .filter { !$0.isRewatch && $0.status?.lowercased() != "dropped" }
            .flatMap { entry -> [String] in
                guard let ids = (entry.show ?? entry.movie)?.ids else { return [] }
                return ids.compactMap { namespace, value in
                    guard let value = value.nilIfBlank else { return nil }
                    return namespace.lowercased() == "imdb" ? value : "\(namespace.lowercased()):\(value)"
                }
            }
    }
}
