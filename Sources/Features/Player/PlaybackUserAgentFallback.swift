import Foundation

/// Automatic retry with a non-browser User-Agent when an addon supplies a `Mozilla/...`
/// User-Agent and the media host rejects it with HTTP 428 or 403.
///
/// Port of upstream's `PlayerPlaybackNetworking` UA-fallback logic and
/// `PlayerRuntimeControllerMpvEvents.tryMpvFallbackUserAgentRetry` / `mpvHttpStatusCodeFromLog`.
/// Hosts that accept the fallback are remembered in memory for the rest of the session (never
/// persisted, bounded to 64 entries, loopback excluded) so later episodes and seeks skip the
/// failing browser-UA attempt.
enum PlaybackUserAgentFallback {
    static let fallbackUserAgent = "NuvioPlayer/1.0"
    static let rejectionStatusCodes: Set<Int> = [428, 403]
    private static let maxRememberedHosts = 64

    private static let lock = NSLock()
    private nonisolated(unsafe) static var rememberedHosts: Set<String> = []

    /// Matches libmpv / FFmpeg HTTP status diagnostics such as `HTTP error 403 Forbidden`
    /// or `HTTP error 428 Precondition Required`.
    private static let httpErrorRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"HTTP error (\d{3})(?:\s+(.+))?"#,
        options: [.caseInsensitive]
    )

    static func isBrowserUserAgent(_ userAgent: String?) -> Bool {
        guard let trimmed = userAgent?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return false }
        return trimmed.lowercased().hasPrefix("mozilla/")
    }

    /// Separates any case variant of `User-Agent` from the remaining HTTP headers so libmpv
    /// receives `user-agent` through its dedicated option instead of duplicating headers.
    /// Port of upstream `extractMpvUserAgentAndHeaders`.
    static func extractUserAgentAndHeaders(
        _ headers: [String: String]
    ) -> (userAgent: String?, otherHeaders: [String: String]) {
        var userAgent: String?
        var otherHeaders: [String: String] = [:]
        for (rawKey, rawValue) in headers {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { continue }
            if key.caseInsensitiveCompare("User-Agent") == .orderedSame {
                userAgent = value
            } else {
                otherHeaders[key] = value
            }
        }
        return (userAgent, otherHeaders)
    }

    static func effectiveUserAgent(in headers: [String: String]) -> String? {
        extractUserAgentAndHeaders(headers).userAgent
    }

    static func withFallbackUserAgent(_ headers: [String: String]) -> [String: String] {
        var updated = extractUserAgentAndHeaders(headers).otherHeaders
        updated["User-Agent"] = fallbackUserAgent
        return updated
    }

    static func shouldRetryWithFallbackUserAgent(
        httpStatus: Int?,
        headers: [String: String],
        alreadyRetried: Bool
    ) -> Bool {
        guard !alreadyRetried,
              let httpStatus,
              rejectionStatusCodes.contains(httpStatus) else { return false }
        return isBrowserUserAgent(effectiveUserAgent(in: headers))
    }

    /// Scans mpv's recent log lines from newest to oldest for an FFmpeg/mpv HTTP status code.
    static func httpStatusCode(fromLogLines lines: [String]) -> Int? {
        guard let regex = httpErrorRegex else { return nil }
        for line in lines.reversed() {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  match.numberOfRanges > 1,
                  let codeRange = Range(match.range(at: 1), in: line),
                  let code = Int(line[codeRange]),
                  (100...599).contains(code) else { continue }
            return code
        }
        return nil
    }

    static func resolvePlaybackHeaders(
        for urlString: String,
        headers: [String: String]
    ) -> [String: String] {
        guard isRememberedHost(for: urlString),
              isBrowserUserAgent(effectiveUserAgent(in: headers)) else {
            return headers
        }
        return withFallbackUserAgent(headers)
    }

    static func isRememberedHost(for urlString: String) -> Bool {
        guard let host = normalizedHost(from: urlString) else { return false }
        lock.lock()
        defer { lock.unlock() }
        return rememberedHosts.contains(host)
    }

    static func rememberHost(for urlString: String) {
        guard let host = normalizedHost(from: urlString), !isLoopback(host) else { return }
        lock.lock()
        defer { lock.unlock() }
        if rememberedHosts.count >= maxRememberedHosts {
            rememberedHosts.removeAll()
        }
        rememberedHosts.insert(host)
    }

    static func clearRememberedHostsForTest() {
        lock.lock()
        defer { lock.unlock() }
        rememberedHosts.removeAll()
    }

    private static func normalizedHost(from urlString: String) -> String? {
        URL(string: urlString)?.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().nilIfBlank
    }

    private static func isLoopback(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]"
    }
}
