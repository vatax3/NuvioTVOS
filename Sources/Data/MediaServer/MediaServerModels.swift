import Foundation

// MARK: - Media kinds & libraries (`ServerModels.kt`)

enum ServerMediaKind: String, Codable, Hashable, CaseIterable, Sendable {
    case movie
    case series
    case collection
    case mixed

    var contentType: String { rawValue }

    var domainType: ContentType {
        switch self {
        case .movie: return .movie
        case .series: return .series
        case .collection, .mixed: return .unknown
        }
    }

    static func fromContentType(_ type: String?) -> ServerMediaKind? {
        switch type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "movie", "film": return .movie
        case "series", "show", "tv", "tvshow": return .series
        default: return nil
        }
    }
}

struct ServerLibrary: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var kind: ServerMediaKind
    var selected: Bool = true

    func holds(_ kind: ServerMediaKind) -> Bool {
        self.kind == kind || (self.kind == .mixed && kind != .collection)
    }
}

struct ServerConnection: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var providerId: String
    var name: String
    var address: String
    var remoteServerId: String
    var remoteUserId: String
    var userName: String
    var credentialRef: String
    var libraries: [ServerLibrary] = []
    var enabled: Bool = true
    var useCatalogMetadata: Bool = false
    var importWatchState: Bool = false

    var selectedLibraries: [ServerLibrary] {
        libraries.filter(\.selected)
    }

    func selectedLibraries(holding kind: ServerMediaKind) -> [ServerLibrary] {
        selectedLibraries.filter { $0.holds(kind) }
    }

    var syncKey: String {
        MediaServerSync.serverKey(
            providerId: providerId,
            remoteServerId: remoteServerId,
            remoteUserId: remoteUserId
        )
    }
}

struct ServerSession: Sendable {
    let connection: ServerConnection
    let token: String
}

struct ServerSignIn: Sendable {
    let address: String
    let serverName: String
    let serverId: String
    let userId: String
    let userName: String
    let token: String
}

// MARK: - Synthetic item identity (`srv1:<connectionId>:<escapedItemId>`)

struct ServerItemRef: Codable, Hashable, Sendable {
    let connectionId: String
    let itemId: String

    private static let prefix = "srv1:"

    func encode() -> String {
        "\(Self.prefix)\(connectionId):\(Self.escapeSegment(itemId))"
    }

    static func isServerId(_ id: String?) -> Bool {
        id?.hasPrefix(prefix) == true
    }

    static func parse(_ id: String?) -> ServerItemRef? {
        guard let id, id.hasPrefix(prefix) else { return nil }
        let body = String(id.dropFirst(prefix.count))
        guard let sep = body.firstIndex(of: ":"),
              sep > body.startIndex,
              body.index(after: sep) < body.endIndex else { return nil }
        let connectionId = String(body[..<sep])
        let rawItemId = String(body[body.index(after: sep)...])
        guard let itemId = unescapeSegment(rawItemId) else { return nil }
        return ServerItemRef(connectionId: connectionId, itemId: itemId)
    }

    private static func escapeSegment(_ value: String) -> String {
        value.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: ":", with: "%3A")
    }

    private static func unescapeSegment(_ value: String) -> String? {
        if value.contains(":") { return nil }
        return value
            .replacingOccurrences(of: "%3A", with: ":", options: .caseInsensitive)
            .replacingOccurrences(of: "%25", with: "%")
    }
}

struct ServerPlaybackTarget: Codable, Hashable, Sendable {
    let item: ServerItemRef
    let mediaSourceId: String?

    var key: String { "\(item.encode()):\(mediaSourceId ?? "")" }
}

// MARK: - Pages, details, candidates & playback

struct ServerPage<T: Sendable>: Sendable {
    let items: [T]
    let totalCount: Int?
}

struct ServerTitle: Sendable {
    let preview: MetaPreview
    let externalIds: [String: String]

    init(preview: MetaPreview, externalIds: [String: String] = [:]) {
        self.preview = preview
        self.externalIds = externalIds
    }
}

struct ServerItemDetails: Sendable {
    let meta: Meta
    let externalIds: [String: String]
    let userStates: [ServerUserState]

    init(meta: Meta, externalIds: [String: String] = [:], userStates: [ServerUserState] = []) {
        self.meta = meta
        self.externalIds = externalIds
        self.userStates = userStates
    }
}

struct ServerUserState: Hashable, Sendable {
    let videoId: String
    let positionMs: Int64
    let durationMs: Int64
    let played: Bool
    let lastPlayedEpochMs: Int64?
    var season: Int? = nil
    var episode: Int? = nil
    var title: String? = nil
}

struct ServerCandidate: Hashable, Sendable {
    let target: ServerPlaybackTarget
    let title: String
    let description: String?
    let filename: String?
    let sizeBytes: Int64?
    let media: ServerMediaFacts

    init(
        target: ServerPlaybackTarget,
        title: String,
        description: String?,
        filename: String?,
        sizeBytes: Int64?,
        media: ServerMediaFacts = ServerMediaFacts()
    ) {
        self.target = target
        self.title = title
        self.description = description
        self.filename = filename
        self.sizeBytes = sizeBytes
        self.media = media
    }
}

/// Port of upstream's `ServerMediaFacts`.
struct ServerMediaFacts: Hashable, Sendable {
    var resolution: Int? = nil
    var videoCodec: String? = nil
    var labels: [String] = []
    var bitrateKbps: Int64? = nil

    private static let standardLines = [4320, 2160, 1440, 1080, 720, 576, 480]

    /// The standard height of a picture, letterboxing aside: 3840×1600 is 2160, 1920×800 is 1080.
    static func lines(width: Int?, height: Int?) -> Int? {
        let lines = max(height ?? 0, (width ?? 0) * 9 / 16)
        guard lines > 0 else { return nil }
        return standardLines.first { lines >= $0 * 9 / 10 } ?? lines
    }

    /// Lines from a server's resolution label: `"4k"`, `"1080"`, `"720p"`, `"sd"`.
    static func lines(label: String?) -> Int? {
        guard let raw = label?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower == "sd" { return 480 }
        if lower.range(of: #"(?<![0-9a-z])(?:4k|uhd)(?![0-9a-z])"#, options: .regularExpression) != nil {
            return 2160
        }
        if let regex = try? NSRegularExpression(pattern: #"(?<![0-9])([0-9]{3,4})p?(?![0-9])"#, options: .caseInsensitive),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let range = Range(match.range(at: 1), in: raw) {
            return Int(raw[range])
        }
        return nil
    }

    static func codecLabel(_ codec: String?) -> String? {
        switch codec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case nil, "": return nil
        case "hevc", "h265", "x265": return "HEVC"
        case "h264", "avc", "x264": return "AVC"
        case "av1": return "AV1"
        case let other?: return other.uppercased()
        }
    }

    static func withoutTitle(display: String?, title: String?) -> String? {
        guard let text = display?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        guard let own = title?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty else {
            return text
        }
        let stripped = text
            .replacingOccurrences(of: own, with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -(),·•"))
        return stripped.isEmpty ? nil : stripped
    }

    var resolutionLabel: String? {
        guard let resolution else { return nil }
        return resolution >= 2160 ? "4K" : "\(resolution)p"
    }
}

enum ServerPlayMethod: String, Sendable {
    case directPlay = "DirectPlay"
    case directStream = "DirectStream"
    case transcode = "Transcode"
}

struct ServerPlaybackSession: Sendable {
    let target: ServerPlaybackTarget
    let mediaSourceId: String
    let url: String
    let headers: [String: String]
    let subtitles: [Subtitle]
    let playSessionId: String?
    let playMethod: ServerPlayMethod
    let durationMs: Int64?
}

enum ServerPlaybackEventType: Sendable {
    case start
    case progress
    case pause
    case resume
    case stop
}

struct ServerPlaybackEvent: Sendable {
    let type: ServerPlaybackEventType
    let positionMs: Int64
    let isPaused: BooleanLiteralType
}

enum ServerFailure: String, Error, Sendable {
    case authRequired = "AUTH_REQUIRED"
    case forbidden = "FORBIDDEN"
    case unreachable = "UNREACHABLE"
    case unsupported = "UNSUPPORTED"
    case notFound = "NOT_FOUND"
    case incomplete = "INCOMPLETE"
    case remotePlaybackBlocked = "REMOTE_PLAYBACK_BLOCKED"
    case failed = "FAILED"
}

struct ServerException: Error, LocalizedError, Sendable {
    let failure: ServerFailure
    let detail: String?

    init(_ failure: ServerFailure, _ detail: String? = nil) {
        self.failure = failure
        self.detail = detail
    }

    var errorDescription: String? {
        detail ?? failure.rawValue
    }
}

// MARK: - Account sync wire shapes (`ServerSync.kt`)

struct SyncedLibrary: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var kind: String
    var selected: Bool
}

struct SyncedServer: Codable, Hashable, Sendable {
    var id: String
    var providerId: String
    var name: String
    var address: String
    var remoteServerId: String
    var remoteUserId: String
    var userName: String
    var token: String
    var libraries: [SyncedLibrary] = []
    var enabled: Bool = true
    var useCatalogMetadata: Bool = false
    var importWatchState: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case id, name, address, token, libraries, enabled
        case providerId = "provider_id"
        case remoteServerId = "remote_server_id"
        case remoteUserId = "remote_user_id"
        case userName = "user_name"
        case useCatalogMetadata = "use_catalog_metadata"
        case importWatchState = "import_watch_state"
    }

    var key: String {
        MediaServerSync.serverKey(
            providerId: providerId,
            remoteServerId: remoteServerId,
            remoteUserId: remoteUserId
        )
    }
}

enum MediaServerSync {
    static func serverKey(providerId: String, remoteServerId: String, remoteUserId: String) -> String {
        "\(providerId)|\(remoteServerId)|\(remoteUserId)"
    }

    /// Port of upstream's `mergeSyncedServers`: remote wins on conflicts while preserving local
    /// connection `id` and `importWatchState` fallback; locally added servers not yet in
    /// `syncedKeys` are retained.
    static func merge(
        local: [SyncedServer],
        remote: [SyncedServer],
        syncedKeys: Set<String>?
    ) -> [SyncedServer] {
        let localByKey = Dictionary(uniqueKeysWithValues: local.map { ($0.key, $0) })
        let remoteKeys = Set(remote.map(\.key))
        let kept = remote.map { server -> SyncedServer in
            guard let existing = localByKey[server.key] else { return server }
            var merged = server
            merged.id = existing.id
            merged.importWatchState = server.importWatchState ?? existing.importWatchState
            return merged
        }
        let added = local.filter { !remoteKeys.contains($0.key) && (syncedKeys == nil || !(syncedKeys?.contains($0.key) ?? false)) }
        return kept + added
    }

    static func toSynced(_ connection: ServerConnection, token: String) -> SyncedServer {
        SyncedServer(
            id: connection.id,
            providerId: connection.providerId,
            name: connection.name,
            address: connection.address,
            remoteServerId: connection.remoteServerId,
            remoteUserId: connection.remoteUserId,
            userName: connection.userName,
            token: token,
            libraries: connection.libraries.map {
                SyncedLibrary(id: $0.id, name: $0.name, kind: $0.kind.contentType, selected: $0.selected)
            },
            enabled: connection.enabled,
            useCatalogMetadata: connection.useCatalogMetadata,
            importWatchState: connection.importWatchState
        )
    }

    static func toConnection(_ server: SyncedServer, id: String, credentialRef: String) -> ServerConnection {
        ServerConnection(
            id: id,
            providerId: server.providerId,
            name: server.name,
            address: server.address,
            remoteServerId: server.remoteServerId,
            remoteUserId: server.remoteUserId,
            userName: server.userName,
            credentialRef: credentialRef,
            libraries: server.libraries.compactMap { lib in
                guard let kind = ServerMediaKind(rawValue: lib.kind) else { return nil }
                return ServerLibrary(id: lib.id, name: lib.name, kind: kind, selected: lib.selected)
            },
            enabled: server.enabled,
            useCatalogMetadata: server.useCatalogMetadata,
            importWatchState: server.importWatchState ?? false
        )
    }
}
