import Foundation

/// Where a title stands in the Nuvio library: upstream's `TrackingListStatus`, as the local
/// library carries it since 1.2.0-beta.7 (4e62bf5ac, b8e04f28c, d896e6f35).
///
/// **The raw values are the wire.** They travel as `status` in the library sync RPCs, which the
/// Android app reads with `TrackingListStatus.fromWireValue`, so they are theirs letter for letter
/// — `plantowatch` and `hold`, not a spelling of ours.
enum LibraryStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case watching
    case planToWatch = "plantowatch"
    case onHold = "hold"
    case completed
    case dropped

    var id: String { rawValue }

    /// `fromWireValue`: case-insensitive, and nil for anything else — an unknown value is read as
    /// no status rather than guessed at.
    static func fromWire(_ value: String?) -> LibraryStatus? {
        guard let value = value?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        return allCases.first { $0.rawValue == value }
    }

    /// `supportedContentTypes`: a film is never "watching" or "on hold".
    func supports(rawType: String) -> Bool {
        switch self {
        case .watching, .onHold: return LibraryStatusRules.isSeriesLike(rawType)
        case .planToWatch, .completed, .dropped:
            return rawType.lowercased() == "movie" || LibraryStatusRules.isSeriesLike(rawType)
        }
    }

    var title: String {
        switch self {
        case .watching: return L10n.text("library.status.watching", fallback: "Watching")
        case .planToWatch: return L10n.text("library.status.plan_to_watch", fallback: "Plan to Watch")
        case .onHold: return L10n.text("library.status.on_hold", fallback: "On Hold")
        case .completed: return L10n.text("library.status.completed", fallback: "Completed")
        case .dropped: return L10n.text("library.status.dropped", fallback: "Dropped")
        }
    }

    var systemImage: String {
        switch self {
        case .watching: return "play.circle"
        case .planToWatch: return "bookmark"
        case .onHold: return "pause.circle"
        case .completed: return "checkmark.circle"
        case .dropped: return "xmark.circle"
        }
    }
}

/// Upstream's `LibraryStatusRules` (d896e6f35, ede40f195): the status watch activity implies.
///
/// A film finished after it was last played is Completed; a series fully watched is Completed,
/// and one with any activity is Watching. A status the viewer chose after the last activity is
/// left alone — the rule only moves an item when something was watched later than the status was
/// set, which is what lets "Dropped" survive the episode that was playing when it was chosen.
enum LibraryStatusRules {
    struct Change: Equatable {
        var rowKey: String
        var status: LibraryStatus
        /// Milliseconds since 1970, the unit `status_updated_at` travels in.
        var statusUpdatedAt: Int64
    }

    /// One title's watch activity, already reduced to what the rule reads.
    struct Activity: Equatable {
        /// Latest finish: a watched mark or a completed progress row.
        var lastCompletedAt: Int64 = 0
        /// Latest unfinished progress row.
        var lastPlayedAt: Int64 = 0
        var isSeriesFullyWatched = false
    }

    /// `isSeriesLikeType`, with 0dcdffd53's `show` and `tvshow`.
    static func isSeriesLike(_ rawType: String) -> Bool {
        ["series", "tv", "show", "tvshow", "anime"].contains(rawType.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// `change`: the move one item's activity calls for, or nil.
    static func change(
        rowKey: String,
        rawType: String,
        current: LibraryStatus?,
        currentUpdatedAt: Int64,
        activity: Activity
    ) -> Change? {
        let isMovie = rawType.lowercased() == "movie"
        guard isMovie || isSeriesLike(rawType) else { return nil }
        let lastActivity = max(activity.lastCompletedAt, activity.lastPlayedAt)
        guard lastActivity > 0 else { return nil }

        let target: LibraryStatus
        if isMovie {
            guard activity.lastCompletedAt >= activity.lastPlayedAt else { return nil }
            target = .completed
        } else {
            target = activity.isSeriesFullyWatched ? .completed : .watching
        }
        let effective = current ?? .planToWatch
        guard target != effective else { return nil }

        let updatedAt: Int64
        if lastActivity > currentUpdatedAt {
            updatedAt = lastActivity
        } else if lastActivity == currentUpdatedAt, effective == .watching, target == .completed {
            updatedAt = lastActivity + 1
        } else {
            return nil
        }
        return Change(rowKey: rowKey, status: target, statusUpdatedAt: updatedAt)
    }

    /// `initialStatus`: what a quick add files a title under — the status its history implies,
    /// Plan to Watch without one.
    static func initialStatus(rawType: String, activity: Activity) -> LibraryStatus {
        change(rowKey: "", rawType: rawType, current: nil, currentUpdatedAt: 0, activity: activity)?.status
            ?? .planToWatch
    }

    /// `withNewerStatusFrom` and the push side of the same comparison, as one decision: which side
    /// of a sync holds the status both should end with.
    enum Merge: Equatable { case keep, adoptRemote, pushLocal }

    static func merge(
        local: LibraryStatus?, localUpdatedAt: Int64,
        remote: LibraryStatus?, remoteUpdatedAt: Int64
    ) -> Merge {
        if let remote, remoteUpdatedAt > localUpdatedAt, remote != local { return .adoptRemote }
        if local != nil, localUpdatedAt > remoteUpdatedAt { return .pushLocal }
        return .keep
    }
}

extension SavedLibraryItem {
    /// `effectiveStatus`: an item saved before statuses existed is Plan to Watch.
    var effectiveStatus: LibraryStatus { status ?? .planToWatch }
}
