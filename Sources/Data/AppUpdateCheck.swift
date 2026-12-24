import Foundation

/// Which release stream update notifications follow — port of upstream `UpdateChannel`.
///
/// Sideloaded tvOS apps cannot install updates themselves, so the channel only governs which
/// releases are surfaced in the launch notification and the About screen:
/// - `stable` reads the canonical AltStore feed (`altstore-source.json`), which only publishes
///   non-prerelease builds.
/// - `beta` reads GitHub releases (including prereleases) and falls back to the AltStore feed if
///   GitHub is unreachable or rate-limited.
enum UpdateChannel: String, SettingsOption {
    case stable = "stable"
    case beta = "beta"

    var displayName: String {
        switch self {
        case .stable: return L10n.text("settings.about.update_channel_stable", fallback: "Stable")
        case .beta: return L10n.text("settings.about.update_channel_beta", fallback: "Beta")
        }
    }

    var summary: String {
        switch self {
        case .stable:
            return L10n.text(
                "settings.about.update_channel_stable_desc",
                fallback: "Intended for everyday use."
            )
        case .beta:
            return L10n.text(
                "settings.about.update_channel_beta_desc",
                fallback: "Early updates that may contain bugs, break features, or behave unexpectedly."
            )
        }
    }

    static func fromStoredValue(_ raw: String?) -> UpdateChannel? {
        guard let raw else { return nil }
        return Self.allCases.first { $0.rawValue.caseInsensitiveCompare(raw) == .orderedSame }
    }

    static func defaultForVersion(_ version: String) -> UpdateChannel {
        SemanticVersion.parse(version)?.isPrerelease == true ? .beta : .stable
    }
}

/// SemVer parser and comparator — port of upstream `VersionUtils.kt` / `SemanticVersion`.
///
/// Preserves backward compatibility with short 2-part versions (`"1.1"` == `"1.1.0"`) while
/// ordering prerelease identifiers per SemVer 2.0.0 (`1.0.88-beta.2 < 1.0.88-beta.10 < 1.0.88`).
struct SemanticVersion: Comparable, Equatable, Sendable {
    var major: Int
    var minor: Int
    var patch: Int
    var prerelease: [String]

    var isPrerelease: Bool { !prerelease.isEmpty }

    static func normalize(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    static func parse(_ raw: String?) -> SemanticVersion? {
        guard let raw else { return nil }
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return nil }

        // Strip optional build metadata (+...)
        let withoutBuild = normalized.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let dashSplit = withoutBuild.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = dashSplit[0].split(separator: ".", omittingEmptySubsequences: false)
        guard coreParts.count == 2 || coreParts.count == 3 else { return nil }

        guard let major = Int(coreParts[0]), major >= 0,
              let minor = Int(coreParts[1]), minor >= 0
        else { return nil }

        let patch: Int
        if coreParts.count == 3 {
            guard let parsedPatch = Int(coreParts[2]), parsedPatch >= 0 else { return nil }
            patch = parsedPatch
        } else {
            patch = 0
        }

        var prerelease: [String] = []
        if dashSplit.count == 2 {
            let preString = String(dashSplit[1])
            guard !preString.isEmpty else { return nil }
            let parts = preString.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else {
                return nil
            }
            prerelease = parts
        }

        return SemanticVersion(major: major, minor: minor, patch: patch, prerelease: prerelease)
    }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        if lhs.prerelease.isEmpty && rhs.prerelease.isEmpty { return false }
        if lhs.prerelease.isEmpty { return false } // stable > prerelease
        if rhs.prerelease.isEmpty { return true }  // prerelease < stable

        for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
            return comparePrereleaseIdentifier(left, right) < 0
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func comparePrereleaseIdentifier(_ left: String, _ right: String) -> Int {
        let leftNumeric = !left.isEmpty && left.allSatisfy(\.isASCII) && left.allSatisfy(\.isNumber)
        let rightNumeric = !right.isEmpty && right.allSatisfy(\.isASCII) && right.allSatisfy(\.isNumber)

        if leftNumeric && rightNumeric {
            let normLeft = String(left.drop { $0 == "0" })
            let normRight = String(right.drop { $0 == "0" })
            let a = normLeft.isEmpty ? "0" : normLeft
            let b = normRight.isEmpty ? "0" : normRight
            if a.count != b.count { return a.count < b.count ? -1 : 1 }
            if a == b { return 0 }
            return a < b ? -1 : 1
        }
        if leftNumeric { return -1 }
        if rightNumeric { return 1 }
        if left == right { return 0 }
        return left < right ? -1 : 1
    }
}

/// Port of upstream `UpdateBannerPolicy.kt`.
enum UpdateBannerPolicy {
    static func shouldShow(
        isRemoteNewer: Bool,
        force: Bool,
        bannerEnabled: Bool,
        dismissedTag: String?,
        updateTag: String
    ) -> Bool {
        guard isRemoteNewer else { return false }
        if force { return true }
        let normalizedDismissed = dismissedTag.map(SemanticVersion.normalize)
        let normalizedUpdate = SemanticVersion.normalize(updateTag)
        return bannerEnabled && normalizedDismissed != normalizedUpdate
    }
}

/// Whether a newer build has been published, read from the AltStore feed (stable) or GitHub
/// releases (beta).
///
/// The stable channel reads the sideloading feed rather than the GitHub releases API for two
/// reasons: it is already the artefact that has to be correct for anyone to install a stable
/// update at all, so a check that reads it fails loudly if the feed is wrong; and it is a single
/// small JSON file with no rate limit worth worrying about.
///
/// The beta channel reads GitHub releases so prereleases (`-beta.N`, `-rc.N`, or `prerelease: true`)
/// can be announced without pushing unstable builds into the shared AltStore feed, falling back to
/// the AltStore feed if GitHub cannot be reached.
///
/// Nothing here installs anything. tvOS has no route from an app to sideloading itself, so the
/// most this can honestly do is notify the viewer a newer build exists and show its release notes.
enum AppUpdateCheck {
    static let feedURL = "https://raw.githubusercontent.com/vatax3/NuvioTVOS/main/altstore-source.json"
    static let releasesURL = "https://api.github.com/repos/vatax3/NuvioTVOS/releases?per_page=25"

    private static let prereleaseNameRegex = try? NSRegularExpression(
        pattern: #"(?:^|[\s._-])(alpha|beta|rc|preview)(?:[\s._-]|$)"#,
        options: [.caseInsensitive]
    )

    struct Available: Equatable, Identifiable {
        var version: String
        var notes: String
        var downloadURL: String
        var isPrerelease: Bool = false

        var id: String { version }
    }

    /// Compares two semantic version strings numerically, including SemVer prerelease suffixes.
    ///
    /// Not a string compare: "1.0.9" sorts after "1.0.23" lexically, which would announce an
    /// update *backwards* for nine releases out of every ten.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        guard let left = SemanticVersion.parse(candidate),
              let right = SemanticVersion.parse(current)
        else { return false }
        return left > right
    }

    /// Reads the newest published version out of an AltStore feed payload.
    static func newest(in payload: Data, channel: UpdateChannel = .stable) -> Available? {
        guard let feed = try? JSONDecoder().decode(Feed.self, from: payload),
              let app = feed.apps.first
        else { return nil }

        let candidates: [(version: SemanticVersion, item: Feed.Version, isPrerelease: Bool)] =
            app.versions.compactMap { item in
                guard !item.version.isEmpty, !item.downloadURL.isEmpty,
                      let parsed = SemanticVersion.parse(item.version)
                else { return nil }
                let prerelease = parsed.isPrerelease
                if channel == .stable && prerelease { return nil }
                return (parsed, item, prerelease)
            }

        guard let best = candidates.max(by: { $0.version < $1.version }) else { return nil }
        return Available(
            version: SemanticVersion.normalize(best.item.version),
            notes: best.item.localizedDescription ?? "",
            downloadURL: best.item.downloadURL,
            isPrerelease: best.isPrerelease
        )
    }

    /// The update to announce from an AltStore feed payload, or nothing.
    static func available(in payload: Data, current: String, channel: UpdateChannel = .stable) -> Available? {
        guard let newest = newest(in: payload, channel: channel),
              isNewer(newest.version, than: current)
        else { return nil }
        return newest
    }

    /// Port of upstream `ReleaseSelector.eligibleReleases` over GitHub Releases JSON.
    static func newest(inGitHubReleases payload: Data, channel: UpdateChannel) -> Available? {
        guard let releases = try? JSONDecoder().decode([GitHubRelease].self, from: payload) else {
            return nil
        }

        struct Candidate {
            var release: GitHubRelease
            var version: SemanticVersion
            var versionString: String
            var isPrerelease: Bool
            var downloadURL: String
        }

        let candidates: [Candidate] = releases.compactMap { release in
            guard !release.draft else { return nil }
            let rawTag = release.tagName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = release.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedVersion: SemanticVersion?
            let rawVersionString: String?
            if let v = SemanticVersion.parse(rawTag) {
                parsedVersion = v
                rawVersionString = rawTag
            } else if let v = SemanticVersion.parse(rawName) {
                parsedVersion = v
                rawVersionString = rawName
            } else {
                parsedVersion = nil
                rawVersionString = nil
            }
            guard let version = parsedVersion, let rawVersion = rawVersionString else { return nil }

            let prerelease = release.prerelease
                || version.isPrerelease
                || matchesPrereleaseName(release.name ?? "")
            guard channel == .beta || !prerelease else { return nil }

            let normalized = SemanticVersion.normalize(rawVersion)
            guard let asset = bestIPAAsset(in: release.assets, version: normalized) else { return nil }

            return Candidate(
                release: release,
                version: version,
                versionString: normalized,
                isPrerelease: prerelease,
                downloadURL: asset.browserDownloadUrl
            )
        }

        guard let best = candidates.max(by: { $0.version < $1.version }) else { return nil }
        return Available(
            version: best.versionString,
            notes: (best.release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            downloadURL: best.downloadURL,
            isPrerelease: best.isPrerelease
        )
    }

    static func available(inGitHubReleases payload: Data, channel: UpdateChannel, current: String) -> Available? {
        guard let newest = newest(inGitHubReleases: payload, channel: channel),
              isNewer(newest.version, than: current)
        else { return nil }
        return newest
    }

    static func fetch(channel: UpdateChannel = .stable, current: String) async -> Available? {
        if channel == .beta, let url = URL(string: releasesURL) {
            var request = URLRequest(url: url)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("NuvioTVOS/\(current)", forHTTPHeaderField: "User-Agent")
            if let (data, response) = try? await IntegrationHTTP.session.data(for: request),
               let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let latest = newest(inGitHubReleases: data, channel: .beta) {
                return isNewer(latest.version, than: current) ? latest : nil
            }
        }
        guard let url = URL(string: feedURL),
              let (data, _) = try? await IntegrationHTTP.session.data(from: url)
        else { return nil }
        return available(in: data, current: current, channel: channel)
    }

    /// The running build's marketing version.
    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    private static func matchesPrereleaseName(_ name: String) -> Bool {
        guard let regex = prereleaseNameRegex, !name.isEmpty else { return false }
        let range = NSRange(name.startIndex..<name.endIndex, in: name)
        return regex.firstMatch(in: name, range: range) != nil
    }

    private static func bestIPAAsset(in assets: [GitHubRelease.Asset], version: String) -> GitHubRelease.Asset? {
        let canonical = "Nuvio-\(version)-tvOS-unsigned.ipa"
        if let exact = assets.first(where: { $0.name == canonical && !$0.browserDownloadUrl.isEmpty }) {
            return exact
        }
        return assets.first(where: {
            $0.name.lowercased().hasSuffix(".ipa") && !$0.browserDownloadUrl.isEmpty
        })
    }

    private struct Feed: Decodable {
        var apps: [App] = []
        struct App: Decodable {
            var versions: [Version] = []
        }
        struct Version: Decodable {
            var version: String = ""
            var downloadURL: String = ""
            var localizedDescription: String?
        }
    }

    private struct GitHubRelease: Decodable {
        var tagName: String?
        var name: String?
        var body: String?
        var draft: Bool = false
        var prerelease: Bool = false
        var assets: [Asset] = []

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case name, body, draft, prerelease, assets
        }

        struct Asset: Decodable {
            var name: String = ""
            var browserDownloadUrl: String = ""

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadUrl = "browser_download_url"
            }
        }
    }
}
