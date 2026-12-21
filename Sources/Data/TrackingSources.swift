import Foundation

/// Which tracking account a preference points at, and what happens when it points at one the
/// viewer never connected.
///
/// Port of upstream's `TrackingSources.kt`. The rule it encodes is the reason this file exists:
/// a source preference is a *request*, not a fact. Choosing Trakt and then signing out — or
/// having the preference arrive from another device through account sync — must fall back to the
/// local data rather than render an empty screen, which is what happened here before.
enum TrackingProviderId: String, Hashable, Sendable, CaseIterable {
    case trakt
    case simkl
    case mdblist

    /// Upstream's `TrackingProviderId.fromStorage`: accepts either the lowercase storage id or
    /// the uppercase enum name.
    static func fromStorage(_ value: String?) -> TrackingProviderId? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        return TrackingProviderId(rawValue: trimmed)
    }

    /// How the service writes its own name, which is what a warning about it has to use.
    var displayName: String {
        switch self {
        case .trakt: return "Trakt"
        case .simkl: return "Simkl"
        case .mdblist: return "MDBList"
        }
    }
}

/// Picker option for `rating_source` (`TraktSettingsDataStore.ratingSource`).
///
/// Upstream removes the key when ratings are off and stores `provider.storageId` (`"trakt"`,
/// `"simkl"`, `"mdblist"`) otherwise. Wrapping the optional in a `SettingsOption` lets
/// `SettingsOptionRow` offer Off alongside the connected providers while the store still writes
/// upstream's exact bytes.
enum RatingSourceOption: String, SettingsOption, CaseIterable {
    case off = ""
    case trakt = "trakt"
    case simkl = "simkl"
    case mdblist = "mdblist"

    init(provider: TrackingProviderId?) {
        switch provider {
        case nil: self = .off
        case .trakt: self = .trakt
        case .simkl: self = .simkl
        case .mdblist: self = .mdblist
        }
    }

    var providerId: TrackingProviderId? {
        switch self {
        case .off: return nil
        case .trakt: return .trakt
        case .simkl: return .simkl
        case .mdblist: return .mdblist
        }
    }

    var displayName: String {
        switch self {
        case .off: return L10n.text("option.off", fallback: "Off")
        case .trakt: return TrackingProviderId.trakt.displayName
        case .simkl: return TrackingProviderId.simkl.displayName
        case .mdblist: return TrackingProviderId.mdblist.displayName
        }
    }

    var descriptionText: String {
        switch self {
        case .off:
            return L10n.text("settings.integrations.ratings_off_desc", fallback: "Hide the rate button.")
        case .trakt:
            return L10n.text("settings.integrations.ratings_trakt_desc", fallback: "Rate movies, shows and episodes.")
        case .simkl:
            return L10n.text("settings.integrations.ratings_simkl_desc", fallback: "Rate movies and shows. Rating a title that isn't in your Simkl lists adds it to them.")
        case .mdblist:
            return L10n.text("settings.integrations.ratings_mdblist_desc", fallback: "Rate movies, shows and episodes.")
        }
    }
}

extension WatchProgressSource {
    /// `nil` for the local case: there is no provider to be authenticated against.
    var providerId: TrackingProviderId? {
        switch self {
        case .local: return nil
        case .trakt: return .trakt
        case .simkl: return .simkl
        case .mdblist: return .mdblist
        }
    }
}

extension LibrarySourceMode {
    var providerId: TrackingProviderId? {
        switch self {
        case .local: return nil
        case .trakt: return .trakt
        case .simkl: return .simkl
        case .mdblist: return .mdblist
        }
    }
}

enum TrackingSources {
    static func effectiveWatchProgressSource(
        _ requested: WatchProgressSource,
        connected: Set<TrackingProviderId>
    ) -> WatchProgressSource {
        guard let provider = requested.providerId else { return .local }
        return connected.contains(provider) ? requested : .local
    }

    static func effectiveLibrarySourceMode(
        _ requested: LibrarySourceMode,
        connected: Set<TrackingProviderId>
    ) -> LibrarySourceMode {
        guard let provider = requested.providerId else { return .local }
        return connected.contains(provider) ? requested : .local
    }

    /// What the picker should offer. Listing a provider the viewer has not signed into would be
    /// offering a choice that silently does nothing.
    static func availableWatchProgressSources(
        connected: Set<TrackingProviderId>
    ) -> [WatchProgressSource] {
        var out: [WatchProgressSource] = [.local]
        if connected.contains(.trakt) { out.append(.trakt) }
        if connected.contains(.simkl) { out.append(.simkl) }
        if connected.contains(.mdblist) { out.append(.mdblist) }
        return out
    }

    static func availableLibrarySourceModes(
        connected: Set<TrackingProviderId>
    ) -> [LibrarySourceMode] {
        var out: [LibrarySourceMode] = [.local]
        if connected.contains(.trakt) { out.append(.trakt) }
        if connected.contains(.simkl) { out.append(.simkl) }
        if connected.contains(.mdblist) { out.append(.mdblist) }
        return out
    }

    static func effectiveRatingSource(
        _ requested: TrackingProviderId?,
        connected: Set<TrackingProviderId>
    ) -> TrackingProviderId? {
        guard let requested, connected.contains(requested) else { return nil }
        return requested
    }

    static func availableRatingSources(
        connected: Set<TrackingProviderId>
    ) -> [RatingSourceOption] {
        var out: [RatingSourceOption] = [.off]
        if connected.contains(.trakt) { out.append(.trakt) }
        if connected.contains(.simkl) { out.append(.simkl) }
        if connected.contains(.mdblist) { out.append(.mdblist) }
        return out
    }
}
