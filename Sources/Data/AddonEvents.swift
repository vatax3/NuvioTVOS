import Foundation
import os

/// Stremio player and library tracking addons: port of upstream's `AddonEventDispatcher.kt` at
/// 1.2.0-beta.5 (868e6a4f0, 9c86bb0e0), which follows the stremio-core protocol.
///
/// An addon that declares the `player` resource is told what is played, paused and stopped, with
/// the position; one that declares `library` is told what enters or leaves the library and what
/// is marked watched or unwatched by hand. Events are fire-and-forget, sent only for the viewer's
/// own actions — never for synced or playback-derived changes — and installing such an addon
/// asks for consent first (`TrackingAddonConsent`).
///
/// Adaptations, each because of how this app is built:
/// - the addons an event goes to are passed in by the caller rather than read from a repository,
///   because the addon list here is per profile (`AddonStore`) and every caller already holds it.
///   They are still chosen when the event is sent, as upstream's router chooses them.
/// - upstream drops ids that belong to its media servers; there are none here.
enum AddonEvents {
    static let playerResource = "player"
    static let libraryResource = "library"
    /// `LIBRARY_EVENT_VIDEOS_COUNT`.
    static let libraryEventVideosCount = 100
    /// `EVENT_TIMEOUT_MS`.
    static let eventTimeout: TimeInterval = 10

    /// `isShortPlaceholderDuration`: a debrid placeholder clip, which is reported to nobody.
    static func isShortPlaceholder(durationMs: Int64) -> Bool {
        (1...120_999).contains(durationMs)
    }

    /// `hasEnabledAddonFor`: whether any enabled addon declares the resource, so a caller can skip
    /// the before-and-after lookups when nobody is listening.
    static func hasEnabledAddon(for resource: String, in addons: [Addon]) -> Bool {
        addons.contains { addon in addon.enabled && addon.resources.contains { $0.name == resource } }
    }

    /// `supportsResource`, exactly: the name as declared, the resource's types (none means any),
    /// and the resource's id prefixes, else the manifest's, else any id.
    static func supports(_ addon: Addon, resource name: String, type: String, id: String) -> Bool {
        addon.resources.contains { resource in
            guard resource.name == name,
                  resource.types.isEmpty || resource.types.contains(type) else { return false }
            let prefixes = resource.idPrefixes.flatMap { $0.isEmpty ? nil : $0 }
                ?? (addon.idPrefixes.isEmpty ? nil : addon.idPrefixes)
            guard let prefixes else { return true }
            return prefixes.contains { id.hasPrefix($0) }
        }
    }

    /// The enabled addons an event goes to, one per base URL.
    static func recipients(resource: String, type: String, id: String, addons: [Addon]) -> [Addon] {
        var seen = Set<String>()
        return addons.filter { addon in
            addon.enabled && supports(addon, resource: resource, type: type, id: id)
                && seen.insert(addon.baseUrl).inserted
        }
    }

    /// `libraryVideoIdChunks`: blanks dropped, duplicates dropped in order, then groups of 100.
    static func videoIdChunks(_ videoIds: [String]) -> [[String]] {
        var seen = Set<String>()
        let ids = videoIds.filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0).inserted
        }
        return stride(from: 0, to: ids.count, by: libraryEventVideosCount).map {
            Array(ids[$0..<min($0 + libraryEventVideosCount, ids.count)])
        }
    }

    /// `buildAddonEventUrl`: `<base>/<resource>/<type>/<id>/<extra>.json`, the base's own query
    /// string moved to the end.
    static func eventURL(
        baseUrl: String, resource: String, type: String, id: String, extra: [(String, String)]
    ) -> String {
        var raw = baseUrl
        while raw.hasSuffix("/") { raw.removeLast() }
        var basePath = raw
        var baseQuery = ""
        if let queryStart = raw.firstIndex(of: "?") {
            basePath = String(raw[..<queryStart])
            while basePath.hasSuffix("/") { basePath.removeLast() }
            baseQuery = String(raw[queryStart...])
        }
        let extraSegment = extra.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
        return "\(basePath)/\(resource)/\(encode(type))/\(encode(id))/\(extraSegment).json\(baseQuery)"
    }

    /// Java's `URLEncoder.encode(value, "UTF-8")` with `+` turned into `%20`, as upstream writes
    /// it: letters, digits and `.-*_` stay, everything else is percent-encoded.
    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    private static let unreserved = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-*_"
    )

    /// `addonEpisodeVideoId`: the episode's own id, or `<series>:<season>:<episode>` when it has
    /// none of its own.
    static func episodeVideoId(contentId: String, videoId: String?, season: Int?, episode: Int?) -> String {
        if let videoId, !videoId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, videoId != contentId {
            return videoId
        }
        return "\(contentId):\(season ?? 0):\(episode ?? 0)"
    }
}

extension Addon {
    /// `isTrackingAddon`: declares `player` or `library`, so installing it needs consent.
    var isTrackingAddon: Bool {
        resources.contains { $0.name == AddonEvents.playerResource || $0.name == AddonEvents.libraryResource }
    }
}

enum AddonPlayerAction: String, Sendable {
    case start, pause, stop
}

enum AddonLibraryAction: String, Sendable {
    case libraryAdd, libraryRemove, watched, unwatched
}

struct AddonPlayerEventTarget: Equatable, Sendable {
    var type: String
    var videoId: String
}

/// Which player events a playback sends: upstream's `emitAddonPlayerEvent`, as a value so the rule
/// can be tested without a player. A pause before any start, and the same action twice for the
/// same video, send nothing; a stop goes only to a video that was started; a new video stops the
/// old one first. `resend` is the seek case: the current state again, at the new position.
struct AddonPlayerEventState: Equatable {
    private(set) var active: AddonPlayerEventTarget?
    private(set) var lastAction: AddonPlayerAction?

    mutating func emit(
        _ action: AddonPlayerAction, target: AddonPlayerEventTarget?, resend: Bool = false
    ) -> [(target: AddonPlayerEventTarget, action: AddonPlayerAction)] {
        if action == .stop {
            guard let active else { return [] }
            self.active = nil
            lastAction = nil
            return [(active, .stop)]
        }
        guard let target else { return [] }
        var events: [(target: AddonPlayerEventTarget, action: AddonPlayerAction)] = []
        if let active, active != target {
            events.append((active, .stop))
            self.active = nil
            lastAction = nil
        }
        if action == .pause, active == nil { return events }
        if !resend, action == lastAction, active == target { return events }
        active = target
        lastAction = action
        events.append((target, action))
        return events
    }
}

/// Delivers the events: one queue per addon, so each addon receives its events in order and a
/// slow or unreachable one delays nobody else (9c86bb0e0).
@MainActor
final class AddonEventDispatcher {
    static let shared = AddonEventDispatcher()

    typealias Sender = @Sendable (URL) async -> Void

    private let send: Sender
    private var queues: [String: Task<Void, Never>] = [:]

    init(send: @escaping Sender = AddonEventDispatcher.request) {
        self.send = send
    }

    func player(
        _ target: AddonPlayerEventTarget, action: AddonPlayerAction,
        currentTimeMs: Int64, durationMs: Int64, addons: [Addon]
    ) {
        dispatch(resource: AddonEvents.playerResource, type: target.type, id: target.videoId, extra: [
            ("action", action.rawValue),
            ("currentTime", String(max(currentTimeMs, 0))),
            ("duration", String(max(durationMs, 0)))
        ], addons: addons)
    }

    func library(type: String, id: String, action: AddonLibraryAction, addons: [Addon]) {
        dispatch(resource: AddonEvents.libraryResource, type: type, id: id,
                 extra: [("action", action.rawValue)], addons: addons)
    }

    func libraryVideos(
        type: String, id: String, action: AddonLibraryAction, videoIds: [String], addons: [Addon]
    ) {
        for chunk in AddonEvents.videoIdChunks(videoIds) {
            dispatch(resource: AddonEvents.libraryResource, type: type, id: id, extra: [
                ("action", action.rawValue),
                ("videoId", chunk.joined(separator: ","))
            ], addons: addons)
        }
    }

    private func dispatch(
        resource: String, type: String, id: String, extra: [(String, String)], addons: [Addon]
    ) {
        guard !type.trimmingCharacters(in: .whitespaces).isEmpty,
              !id.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        for addon in AddonEvents.recipients(resource: resource, type: type, id: id, addons: addons) {
            let string = AddonEvents.eventURL(
                baseUrl: addon.baseUrl, resource: resource, type: type, id: id, extra: extra
            )
            guard let url = URL(string: string) else { continue }
            enqueue(url, for: addon.baseUrl)
        }
    }

    private func enqueue(_ url: URL, for baseUrl: String) {
        let previous = queues[baseUrl]
        let send = send
        queues[baseUrl] = Task {
            await previous?.value
            await send(url)
        }
    }

    // MARK: The viewer's own writes

    /// `withAddonLibraryEvent`: a title entered or left the library.
    func libraryMembership(type: String, id: String, added: Bool, addons: [Addon]) {
        library(type: type, id: id, action: added ? .libraryAdd : .libraryRemove, addons: addons)
    }

    /// A film, or any title watched as one video, marked by hand. `wasWatched` is the state before
    /// the mark: marking what already was, or clearing what never was, sends nothing.
    func titleWatched(type: String, id: String, watched: Bool, wasWatched: Bool, addons: [Addon]) {
        guard watched != wasWatched else { return }
        library(type: type, id: id, action: watched ? .watched : .unwatched, addons: addons)
    }

    /// Episodes marked by hand, already narrowed by the caller to those whose state changes — the
    /// filter upstream's batch marks apply. Sent in groups of a hundred video ids.
    func episodesWatched(type: String, contentId: String, videoIds: [String], watched: Bool, addons: [Addon]) {
        guard !videoIds.isEmpty else { return }
        libraryVideos(type: type, id: contentId, action: watched ? .watched : .unwatched,
                      videoIds: videoIds, addons: addons)
    }

    private static let log = Logger(subsystem: "com.nuvio.tvos", category: "AddonEvents")

    /// `sendEvent`: a GET with `Cache-Control: no-cache`, ten seconds at most, the answer unread.
    nonisolated static func request(_ url: URL) async {
        var request = URLRequest(url: url, timeoutInterval: AddonEvents.eventTimeout)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        do {
            _ = try await URLSession.shared.data(for: request)
        } catch {
            log.warning("Addon event failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
