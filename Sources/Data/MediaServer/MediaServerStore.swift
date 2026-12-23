import Foundation
import Observation
import os

/// Profile-scoped store for personal media servers (Jellyfin, Emby, Plex) — port of upstream's
/// `ServerRepository`, `ServerMatcher`, and `ServerStreams`.
@Observable
@MainActor
final class MediaServerStore {
    struct HomeShelf: Identifiable, Sendable {
        let id: String
        let title: String
        let subtitle: String
        let items: [MetaPreview]
    }

    struct SyncState: Codable, Equatable, Sendable {
        var syncedKeys: Set<String>? = nil
        var pendingPush: Bool = false
    }

    private(set) var connections: [ServerConnection] = []
    private(set) var homeShelves: [HomeShelf] = []
    private(set) var revision: Int = 0
    /// Incremented only on local viewer edits (never when applying a remote pull), so `RootView`
    /// triggers a push without creating a sync loop.
    private(set) var localChangeVersion: Int = 0
    private(set) var syncState = SyncState()
    private(set) var isRefreshingShelves = false

    @ObservationIgnored private let storage: JSONFileStore<[ServerConnection]>
    @ObservationIgnored private let syncStorage: JSONFileStore<SyncState>
    @ObservationIgnored private let providers: [String: any MediaServerProvider]
    @ObservationIgnored private let log = Logger(subsystem: "com.nuvio.tvos", category: "MediaServer")

    init(
        storage: JSONFileStore<[ServerConnection]> = JSONFileStore(filename: "media-servers.json", durability: .critical),
        syncStorage: JSONFileStore<SyncState> = JSONFileStore(filename: "media-servers-sync.json", durability: .critical),
        providers: [any MediaServerProvider] = [
            MediaBrowserProvider(flavor: .jellyfin),
            MediaBrowserProvider(flavor: .emby),
            PlexProvider(),
            SiloProvider()
        ]
    ) {
        self.storage = storage
        self.syncStorage = syncStorage
        self.providers = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) })
        self.connections = storage.load() ?? []
        self.syncState = syncStorage.load() ?? SyncState()
    }

    var enabledConnections: [ServerConnection] {
        connections.filter(\.enabled)
    }

    var hasEnabledServer: Bool {
        !enabledConnections.isEmpty
    }

    func connection(id: String) -> ServerConnection? {
        connections.first { $0.id == id }
    }

    func provider(for connection: ServerConnection) -> (any MediaServerProvider)? {
        providers[connection.providerId]
    }

    func providerDisplayName(_ providerId: String) -> String {
        providers[providerId]?.displayName ?? providerId.capitalized
    }

    func sourceLabel(for connection: ServerConnection) -> String {
        let duplicate = connections.filter { $0.name.caseInsensitiveCompare(connection.name) == .orderedSame }.count > 1
        return duplicate ? "\(connection.name) (\(providerDisplayName(connection.providerId)))" : connection.name
    }

    // MARK: - Connection lifecycle

    func signInMediaBrowser(
        flavor: MediaBrowserProvider.Flavor,
        address: String,
        username: String,
        password: String
    ) async throws -> ServerConnection {
        guard let provider = providers[flavor.rawValue] else { throw ServerException(.unsupported) }
        let signIn = try await provider.signIn(address: address, username: username, password: password)
        return try await saveConnection(providerId: flavor.rawValue, signIn: signIn)
    }

    func addPlexServer(
        server: PlexDiscoveredServer,
        account: PlexAccountInfo
    ) async throws -> ServerConnection {
        guard let address = server.bestAddress else {
            throw ServerException(.unreachable, "Server is unreachable")
        }
        let signIn = ServerSignIn(
            address: address,
            serverName: server.name,
            serverId: server.machineId,
            userId: account.id,
            userName: account.name,
            token: server.accessToken
        )
        return try await saveConnection(providerId: "plex", signIn: signIn)
    }

    func addSiloServer(signIn: ServerSignIn) async throws -> ServerConnection {
        try await saveConnection(providerId: "silo", signIn: signIn)
    }

    private func saveConnection(providerId: String, signIn: ServerSignIn) async throws -> ServerConnection {
        let key = MediaServerSync.serverKey(
            providerId: providerId,
            remoteServerId: signIn.serverId,
            remoteUserId: signIn.userId
        )
        let existing = connections.first { $0.syncKey == key }
        let id = existing?.id ?? UUID().uuidString.lowercased()
        let credRef = existing?.credentialRef ?? "mediaserver.token.\(id)"
        KeychainStore.setString(signIn.token, forKey: credRef)

        var conn = ServerConnection(
            id: id,
            providerId: providerId,
            name: signIn.serverName,
            address: signIn.address,
            remoteServerId: signIn.serverId,
            remoteUserId: signIn.userId,
            userName: signIn.userName,
            credentialRef: credRef,
            libraries: existing?.libraries ?? [],
            enabled: existing?.enabled ?? true,
            useCatalogMetadata: existing?.useCatalogMetadata ?? false,
            importWatchState: existing?.importWatchState ?? false
        )

        if let provider = providers[providerId] {
            let fetched = (try? await provider.libraries(session: ServerSession(connection: conn, token: signIn.token))) ?? []
            if !fetched.isEmpty {
                let prevSelected = Dictionary(uniqueKeysWithValues: conn.libraries.map { ($0.id, $0.selected) })
                conn.libraries = fetched.map { lib in
                    var copy = lib
                    if let prev = prevSelected[lib.id] { copy.selected = prev }
                    return copy
                }
            }
        }

        if let idx = connections.firstIndex(where: { $0.id == id }) {
            connections[idx] = conn
        } else {
            connections.append(conn)
        }
        persist()
        return conn
    }

    func removeConnection(id: String) {
        if let conn = connection(id: id) {
            KeychainStore.removeValue(forKey: conn.credentialRef)
        }
        connections.removeAll { $0.id == id }
        homeShelves.removeAll { $0.id.hasPrefix("\(id):") }
        persist()
    }

    func setEnabled(_ enabled: Bool, for id: String) {
        guard let idx = connections.firstIndex(where: { $0.id == id }) else { return }
        connections[idx].enabled = enabled
        persist()
    }

    func toggleLibrary(connectionId: String, libraryId: String) {
        guard let cIdx = connections.firstIndex(where: { $0.id == connectionId }),
              let lIdx = connections[cIdx].libraries.firstIndex(where: { $0.id == libraryId }) else { return }
        connections[cIdx].libraries[lIdx].selected.toggle()
        persist()
    }

    func setUseCatalogMetadata(_ value: Bool, for id: String) {
        guard let idx = connections.firstIndex(where: { $0.id == id }) else { return }
        connections[idx].useCatalogMetadata = value
        persist()
    }

    func setImportWatchState(_ value: Bool, for id: String) {
        guard let idx = connections.firstIndex(where: { $0.id == id }) else { return }
        connections[idx].importWatchState = value
        persist()
    }

    func refreshLibraries(for id: String) async throws {
        guard let idx = connections.firstIndex(where: { $0.id == id }),
              let session = session(for: id),
              let provider = providers[connections[idx].providerId] else {
            throw ServerException(.notFound)
        }
        let fetched = try await provider.libraries(session: session)
        let prevSelected = Dictionary(uniqueKeysWithValues: connections[idx].libraries.map { ($0.id, $0.selected) })
        connections[idx].libraries = fetched.map { lib in
            var copy = lib
            if let prev = prevSelected[lib.id] { copy.selected = prev }
            return copy
        }
        persist()
    }

    // MARK: - Home shelves

    func refreshHomeShelves() async {
        let active = enabledConnections
        guard !active.isEmpty else {
            homeShelves = []
            return
        }
        guard !isRefreshingShelves else { return }
        isRefreshingShelves = true
        defer { isRefreshingShelves = false }

        var built: [HomeShelf] = []
        for conn in active {
            guard let session = session(for: conn.id),
                  let provider = providers[conn.providerId] else { continue }
            let label = sourceLabel(for: conn)
            for library in conn.selectedLibraries {
                do {
                    let page = try await provider.libraryPage(session: session, library: library, start: 0, limit: 25)
                    if !page.items.isEmpty {
                        built.append(HomeShelf(
                            id: "\(conn.id):\(library.id)",
                            title: library.name,
                            subtitle: label,
                            items: page.items.map(\.preview)
                        ))
                    }
                } catch {
                    log.warning("Failed to load \(conn.name)/\(library.name): \(error.localizedDescription)")
                }
            }
        }
        homeShelves = built
    }

    // MARK: - Search

    func search(query: String, limit: Int = 20) async -> [MetaPreview] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var out: [MetaPreview] = []
        for conn in enabledConnections {
            guard let session = session(for: conn.id),
                  let provider = providers[conn.providerId] else { continue }
            let libs = conn.selectedLibraries
            guard !libs.isEmpty else { continue }
            if let results = try? await provider.search(session: session, kind: .mixed, libraries: libs, query: trimmed, limit: limit) {
                out.append(contentsOf: results.map(\.preview))
            }
        }
        return out
    }

    // MARK: - Details (`srv1:`)

    func details(for serverId: String) async throws -> ServerItemDetails {
        guard let ref = ServerItemRef.parse(serverId),
              let session = session(for: ref.connectionId),
              let provider = providers[session.connection.providerId] else {
            throw ServerException(.notFound)
        }
        return try await provider.details(session: session, itemId: ref.itemId)
    }

    // MARK: - Streams (native `srv1:` + Stremio title matching)

    func canServe(videoId: String) -> Bool {
        if let ref = ServerItemRef.parse(videoId) {
            return connection(id: ref.connectionId)?.enabled == true
        }
        return hasEnabledServer
    }

    func streams(
        type: String,
        videoId: String,
        contentId: String,
        title: String?,
        year: Int?,
        imdbId: String?,
        season: Int?,
        episode: Int?,
        debridTemplates: DebridStreamTemplates? = nil
    ) async -> [Stream] {
        // Direct native server item (`srv1:...`)
        if let ref = ServerItemRef.parse(videoId) {
            return (try? await streamsForRef(ref, debridTemplates: debridTemplates)) ?? []
        }

        // Match Stremio titles against enabled servers by external IDs or title + year.
        guard let kind = ServerMediaKind.fromContentType(type) else { return [] }
        var ids: [String: String] = [:]
        if let imdb = imdbId?.nilIfBlank { ids["imdb"] = imdb }
        else if contentId.lowercased().hasPrefix("tt") { ids["imdb"] = contentId }
        let parts = contentId.split(separator: ":", maxSplits: 1).map(String.init)
        if parts.count == 2, ["tmdb", "tvdb", "imdb"].contains(parts[0].lowercased()) {
            ids[parts[0].lowercased()] = parts[1]
        }
        let query = ServerTitleQuery(ids: ids, name: title, year: year)

        var out: [Stream] = []
        for conn in enabledConnections {
            guard let session = session(for: conn.id),
                  let provider = providers[conn.providerId] else { continue }
            let libs = conn.selectedLibraries(holding: kind)
            guard !libs.isEmpty else { continue }
            for lib in libs {
                guard let candidates = try? await provider.lookupTitle(session: session, library: lib, query: query),
                      let matched = bestMatch(in: candidates, query: query) else { continue }
                let targetItemId: String
                if kind == .series, let season, let episode {
                    guard let epId = try? await provider.findEpisode(
                        session: session, seriesItemId: matched.itemId, season: season, episode: episode
                    ) else { continue }
                    targetItemId = epId
                } else {
                    targetItemId = matched.itemId
                }
                let ref = ServerItemRef(connectionId: conn.id, itemId: targetItemId)
                if let streams = try? await streamsForRef(ref, debridTemplates: debridTemplates) {
                    out.append(contentsOf: streams)
                }
                break
            }
        }
        return out
    }

    private func streamsForRef(
        _ ref: ServerItemRef,
        debridTemplates: DebridStreamTemplates? = nil
    ) async throws -> [Stream] {
        guard let session = session(for: ref.connectionId),
              let provider = providers[session.connection.providerId] else {
            throw ServerException(.notFound)
        }
        let label = sourceLabel(for: session.connection)
        let service = provider.displayName
        let candidates = try await provider.candidates(session: session, itemId: ref.itemId)
        return candidates.map { candidate in
            let formatted = debridTemplates.map { templates in
                DebridStreamFormatter.renderServerCandidate(
                    candidate,
                    service: service,
                    server: session.connection.name,
                    source: label,
                    templates: templates
                )
            }
            return Stream(
                name: formatted?.name.nilIfBlank ?? candidate.title,
                title: nil,
                description: formatted?.description.nilIfBlank ?? candidate.description,
                url: nil,
                ytId: nil,
                infoHash: nil,
                fileIdx: nil,
                externalUrl: nil,
                behaviorHints: StreamBehaviorHints(
                    notWebReady: nil,
                    bingeGroup: nil,
                    countryWhitelist: nil,
                    proxyHeaders: nil,
                    videoSize: candidate.sizeBytes,
                    filename: candidate.filename
                ),
                addonName: label,
                addonLogo: nil,
                quality: candidate.media.resolutionLabel,
                qualityValue: candidate.media.resolution ?? -1,
                serverTarget: candidate.target
            )
        }
    }

    private func bestMatch(in entries: [ServerIndexEntry], query: ServerTitleQuery) -> ServerIndexEntry? {
        // 1. Exact external ID match (imdb > tmdb > tvdb)
        for key in ["imdb", "tmdb", "tvdb"] {
            if let wanted = query.ids[key]?.nilIfBlank,
               let match = entries.first(where: { $0.ids[key]?.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return match
            }
        }
        // 2. Exact title + optional year match
        guard let wantedTitle = query.name?.trimmingCharacters(in: .whitespacesAndNewlines), !wantedTitle.isEmpty else {
            return nil
        }
        return entries.first { entry in
            guard let t = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  t.caseInsensitiveCompare(wantedTitle) == .orderedSame else { return false }
            if let y1 = query.year, let y2 = entry.year { return abs(y1 - y2) <= 1 }
            return true
        }
    }

    // MARK: - Playback & reporting

    func preparePlayback(target: ServerPlaybackTarget) async throws -> ServerPlaybackSession {
        guard let session = session(for: target.item.connectionId),
              let provider = providers[session.connection.providerId] else {
            throw ServerException(.notFound)
        }
        return try await provider.preparePlayback(session: session, target: target)
    }

    func reportPlayback(_ playback: ServerPlaybackSession, event: ServerPlaybackEvent) async {
        guard let session = session(for: playback.target.item.connectionId),
              let provider = providers[session.connection.providerId] else { return }
        await provider.report(session: session, playback: playback, event: event)
    }

    func setPlayed(ref: ServerItemRef, played: Bool) async {
        guard let session = session(for: ref.connectionId),
              let provider = providers[session.connection.providerId] else { return }
        try? await provider.setPlayed(session: session, itemId: ref.itemId, played: played)
    }

    // MARK: - Nuvio account sync helpers

    func exportSyncedServers() -> [SyncedServer] {
        connections.compactMap { conn in
            guard let token = KeychainStore.string(forKey: conn.credentialRef), !token.isEmpty else { return nil }
            return MediaServerSync.toSynced(conn, token: token)
        }
    }

    func applySyncResult(merged: [SyncedServer], remoteKeys: Set<String>) {
        var next: [ServerConnection] = []
        for server in merged {
            guard providers[server.providerId] != nil else { continue }
            let existing = connections.first { $0.syncKey == server.key }
            let id = existing?.id ?? (server.id.nilIfBlank ?? UUID().uuidString.lowercased())
            let credRef = existing?.credentialRef ?? "mediaserver.token.\(id)"
            KeychainStore.setString(server.token, forKey: credRef)
            next.append(MediaServerSync.toConnection(server, id: id, credentialRef: credRef))
        }
        // Clean up tokens for servers removed on another device.
        let keptIds = Set(next.map(\.id))
        for removed in connections where !keptIds.contains(removed.id) {
            KeychainStore.removeValue(forKey: removed.credentialRef)
        }
        connections = next
        syncState = SyncState(syncedKeys: remoteKeys, pendingPush: false)
        syncStorage.save(syncState)
        persist(markLocalChange: false)
    }

    func markSyncPushed(syncedKeys: Set<String>) {
        syncState = SyncState(syncedKeys: syncedKeys, pendingPush: false)
        syncStorage.save(syncState)
    }

    // MARK: - Internals

    private func session(for connectionId: String) -> ServerSession? {
        guard let conn = connection(id: connectionId),
              let token = KeychainStore.string(forKey: conn.credentialRef),
              !token.isEmpty else { return nil }
        return ServerSession(connection: conn, token: token)
    }

    private func persist(markLocalChange: Bool = true) {
        revision += 1
        storage.save(connections)
        if markLocalChange {
            syncState.pendingPush = true
            syncStorage.save(syncState)
            localChangeVersion += 1
        }
    }
}
