import Foundation

struct ServerTitleQuery: Sendable {
    var ids: [String: String]
    var name: String?
    var year: Int?
}

struct ServerIndexEntry: Sendable {
    let itemId: String
    let ids: [String: String]
    let year: Int?
    let title: String?
}

/// Port of upstream's `ServerProvider` — implemented by Jellyfin, Emby, and Plex.
protocol MediaServerProvider: Sendable {
    var id: String { get }
    var displayName: String { get }
    var minimumVersion: String { get }

    func signIn(address: String, username: String, password: String) async throws -> ServerSignIn
    func libraries(session: ServerSession) async throws -> [ServerLibrary]
    func libraryPage(
        session: ServerSession,
        library: ServerLibrary,
        start: Int,
        limit: Int
    ) async throws -> ServerPage<ServerTitle>
    func details(session: ServerSession, itemId: String) async throws -> ServerItemDetails
    func candidates(session: ServerSession, itemId: String) async throws -> [ServerCandidate]
    func preparePlayback(session: ServerSession, target: ServerPlaybackTarget) async throws -> ServerPlaybackSession
    func report(session: ServerSession, playback: ServerPlaybackSession, event: ServerPlaybackEvent) async
    func search(
        session: ServerSession,
        kind: ServerMediaKind,
        libraries: [ServerLibrary],
        query: String,
        limit: Int
    ) async throws -> [ServerTitle]
    func setPlayed(session: ServerSession, itemId: String, played: BooleanLiteralType) async throws
    func lookupTitle(
        session: ServerSession,
        library: ServerLibrary,
        query: ServerTitleQuery
    ) async throws -> [ServerIndexEntry]
    func findEpisode(
        session: ServerSession,
        seriesItemId: String,
        season: Int,
        episode: Int
    ) async throws -> String?
}

extension MediaServerProvider {
    func signIn(address: String, username: String, password: String) async throws -> ServerSignIn {
        throw ServerException(.unsupported)
    }

    func report(session: ServerSession, playback: ServerPlaybackSession, event: ServerPlaybackEvent) async {}
}

/// Normalizes a user-typed server address (`normalizeServerAddress` in `MediaBrowserClient.kt`).
func normalizeMediaServerAddress(_ input: String, apiPath: String = "") -> String? {
    var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    while value.hasSuffix("/") { value.removeLast() }
    guard !value.isEmpty else { return nil }
    if !value.contains("://") { value = "http://\(value)" }
    guard var components = URLComponents(string: value),
          let host = components.host, !host.isEmpty,
          components.user == nil, components.password == nil else { return nil }
    var path = components.percentEncodedPath
    while path.hasSuffix("/") { path.removeLast() }
    if path.lowercased().hasSuffix("/web/index.html") {
        path = String(path.dropLast("/web/index.html".count))
    } else if path.lowercased().hasSuffix("/web") {
        path = String(path.dropLast("/web".count))
    }
    while path.hasSuffix("/") { path.removeLast() }
    if !apiPath.isEmpty, path.lowercased().hasSuffix(apiPath.lowercased()) {
        path = String(path.dropLast(apiPath.count))
    }
    components.percentEncodedPath = path
    components.query = nil
    components.fragment = nil
    guard var result = components.url?.absoluteString else { return nil }
    while result.hasSuffix("/") { result.removeLast() }
    return result
}

func mediaServerDeviceId() -> String {
    let key = "nuvio_media_server_device_id"
    if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
        return existing
    }
    let fresh = UUID().uuidString.lowercased()
    UserDefaults.standard.set(fresh, forKey: key)
    return fresh
}
