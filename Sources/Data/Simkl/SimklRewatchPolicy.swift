import Foundation

/// Where Simkl counts a playback as watched — upstream's `SimklRewatchMode.kt` and
/// `PlayerContentEndPolicy.kt` (1.2.0-beta.4), the completion half.
///
/// The viewer picks a threshold from 80% (Simkl's own bar: it marks a title watched there, so the
/// slider cannot start lower) to 100%. It rides on every scrobble call as `min_progress`, so the
/// account and this device judge a stop by the same number. An IntroDB credits marker, read five
/// seconds early, takes its place when there is one: a playback that reached the credits has
/// finished, whatever the viewer's floor.
enum SimklCompletion {
    /// `SIMKL_REWATCH_MIN_PROGRESS_PERCENT`.
    static let simklBarPercent: Double = 80
    static let thresholdRange = 80...100
    static let defaultThresholdPercent = 80
    /// What Simkl accepts for `min_progress`; it floors and clamps to this itself.
    static let minProgressRange = 50...100
    /// `CONTENT_END_TOLERANCE_SECONDS`: a fixed margin, not a share of the runtime.
    static let contentEndToleranceSeconds: Double = 5

    static func coercedThreshold(_ percent: Int) -> Int {
        min(thresholdRange.upperBound, max(thresholdRange.lowerBound, percent))
    }

    /// `resolvedSimklCompletionPercent`: the marker when there is one at or above Simkl's bar,
    /// the viewer's threshold otherwise.
    static func resolvedPercent(userThreshold: Double, contentEnd: Double?) -> Double {
        let user = userThreshold.isFinite ? max(userThreshold, simklBarPercent) : simklBarPercent
        guard let marker = contentEnd, marker.isFinite, marker >= simklBarPercent else { return user }
        return marker
    }

    /// `simklMinProgressPercent`: floored and clamped once, then used both in the query and here.
    static func minProgress(_ percent: Double) -> Int {
        guard percent.isFinite else { return Int(simklBarPercent) }
        return min(minProgressRange.upperBound, max(minProgressRange.lowerBound, Int(percent)))
    }

    /// `simklCompletionThresholdPercent`.
    static func thresholdPercent(userThreshold: Int, contentEnd: Double?) -> Double {
        Double(minProgress(resolvedPercent(userThreshold: Double(userThreshold), contentEnd: contentEnd)))
    }

    /// `contentEndPercent` with `contentEndWithTolerance`: the earliest outro or film-credits
    /// marker, as a percentage of the duration, read five seconds early. Nil when there is none or
    /// it makes no sense, so the viewer's threshold decides.
    static func contentEndPercent(segments: [SkipSegment], duration: Double) -> Double? {
        guard duration > 0 else { return nil }
        guard let start = segments.filter({ $0.kind == .outro || $0.kind == .movieCredits }).map(\.start).min(),
              start.isFinite, start > 0, start < duration
        else { return nil }
        let percent = start / duration * 100
        return max(0, percent - contentEndToleranceSeconds / duration * 100)
    }

    /// `localCompletionThresholdFor`: while Simkl is the progress source, a row this device saves
    /// is finished where Simkl would count it. It only ever raises the bar.
    static func localThreshold(base: Double, simklPercent: Double?) -> Double {
        guard let simklPercent, simklPercent.isFinite else { return base }
        return max(base, min(1, simklPercent / 100))
    }
}

/// `simkl_rewatch_mode`: how rewatches are recorded on Simkl. Simkl needs an explicit opt-in, so
/// Off is the default. Automatic asks for a rewatch on every finished playback; Ask (upstream's
/// `SEMI_AUTOMATIC`) asks once before a playback that would open a run. A run the account holds is
/// shown while either recording mode is on, never while Off. Stored by name, read ignoring case.
enum SimklRewatchMode: String, SettingsOption, Sendable {
    case off = "OFF"
    case semiAutomatic = "SEMI_AUTOMATIC"
    case automatic = "AUTOMATIC"

    init(storage: String?) {
        let normalized = storage?.trimmingCharacters(in: .whitespaces) ?? ""
        self = Self.allCases.first { $0.rawValue.caseInsensitiveCompare(normalized) == .orderedSame } ?? .off
    }

    var displayName: String {
        switch self {
        case .off: return L10n.text("option.simkl_rewatch.off", fallback: "Off")
        case .semiAutomatic: return L10n.text("option.simkl_rewatch.semi", fallback: "Semi-automatic")
        case .automatic: return L10n.text("option.simkl_rewatch.automatic", fallback: "Automatic")
        }
    }

    var summary: String {
        switch self {
        case .off:
            return L10n.text("option.simkl_rewatch.off_sub", fallback: "Don't log repeat viewings to Simkl or display active rewatch sessions in Continue Watching.")
        case .semiAutomatic:
            return L10n.text("option.simkl_rewatch.semi_sub", fallback: "Ask once before starting a new rewatch session. Once active, remaining episodes in the run log automatically.")
        case .automatic:
            return L10n.text("option.simkl_rewatch.automatic_sub", fallback: "Automatically start a rewatch session and log repeat viewings whenever you replay a completed title.")
        }
    }
}

/// Upstream's rewatch rules (`SimklRewatchMode.kt`), apart from the completion point above.
enum SimklRewatchPolicy {
    /// `SIMKL_REWATCH_MIN_GAP_MS`: Simkl merges two watches of the same item this close together.
    static let minimumGap: TimeInterval = 48 * 60 * 60
    /// `SIMKL_REWATCH_SESSION_READ_DELAYS_MS`: Simkl publishes a session some time after the write.
    static let sessionReadDelays: [Duration] = [.seconds(3), .seconds(10), .seconds(25)]
    /// `SIMKL_REWATCH_RECHECK_DELAYS_MS`: when the write itself came back as an error.
    static let recheckDelays: [Duration] = [.seconds(2), .seconds(5)]
    /// `TRACKING_COMPLETION_BAR_PERCENT`: a start at or above it is the tail of a viewing, not one.
    static let completionBarPercent: Double = 80
    static let freePlan = "free"

    /// `isSimklRewatchPlanEligible`: Pro and VIP only. An unknown plan stays ineligible: the flag on
    /// a free account spends a rate-limit slot and is dropped.
    static func isPlanEligible(_ accountType: String?) -> Bool {
        let normalized = accountType?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return normalized == "pro" || normalized == "vip"
    }

    /// `isSimklRewatchModeSelectable`: a free account keeps Off and is offered an upgrade.
    static func isModeSelectable(_ mode: SimklRewatchMode, accountType: String?) -> Bool {
        mode == .off || isPlanEligible(accountType)
    }

    /// `shouldLoadSimklPlanForRewatches`: rewatches are on and this device never stored the plan —
    /// an account connected before the plan was kept, or a mode that arrived by settings sync.
    static func shouldLoadPlan(mode: SimklRewatchMode, isAuthenticated: Bool, accountType: String?) -> Bool {
        mode != .off && isAuthenticated && accountType == nil
    }

    /// `simklPlaybackHadSession`: a playback that began below the bar had a session; one that
    /// resumed above the bar but below Simkl's own completion point is still an unfinished viewing.
    static func playbackHadSession(hasPlaybackSession: Bool, startProgress: Double?, completionThreshold: Double) -> Bool {
        hasPlaybackSession || (startProgress.map { $0 < completionThreshold } ?? false)
    }

    /// `shouldRecordSimklRewatchOnStop`: whether a stop carries `allow_rewatch=yes`. Automatic does
    /// on every finished playback with a session; Ask only where a run is open or the viewer said yes.
    static func shouldRecordOnStop(
        mode: SimklRewatchMode,
        accountType: String?,
        isStop: Bool,
        progress: Double,
        completionThreshold: Double = SimklCompletion.simklBarPercent,
        hasRunningSession: Bool = false,
        consented: Bool = false,
        hasPlaybackSession: Bool = true
    ) -> Bool {
        guard mode != .off, isPlanEligible(accountType), isStop, hasPlaybackSession,
              progress >= completionThreshold
        else { return false }
        return mode == .automatic || hasRunningSession || consented
    }

    /// `shouldRecordSimklRewatchOnMark`: a mark of something already watched is a repeat, which a
    /// plain add records as nothing; "Mark as rewatched" asks for one directly.
    static func shouldRecordOnMark(mode: SimklRewatchMode, accountType: String?, isRepeatViewing: Bool, explicitRewatch: Bool = false) -> Bool {
        (explicitRewatch || isRepeatViewing) && mode != .off && isPlanEligible(accountType)
    }

    /// `simklHistoryRewatchWasRecorded`: the count says the write landed; the status alone can name
    /// a session the episode was folded out of inside the two-day gap.
    static func historyRewatchWasRecorded(status: String?, addedCount: Int) -> Bool {
        guard addedCount > 0 else { return false }
        switch status?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "active", "completed", "closed": return true
        default: return false
        }
    }

    /// `SimklPriorWatch`: what the account knew about the item before this playback.
    struct PriorWatch: Equatable, Sendable {
        var wasWatched: Bool
        var watchedAt: Date?
        static let none = PriorWatch(wasWatched: false, watchedAt: nil)
    }

    /// `shouldAskToStartSimklRewatch`: only in Ask mode, on Pro/VIP, for something already watched
    /// more than 48 hours ago (or at an unknown time), and not for a start above the bar.
    static func shouldAsk(mode: SimklRewatchMode, accountType: String?, priorWatch: PriorWatch, now: Date, progress: Double = 0) -> Bool {
        guard mode == .semiAutomatic, isPlanEligible(accountType), progress < completionBarPercent,
              priorWatch.wasWatched
        else { return false }
        guard let watchedAt = priorWatch.watchedAt else { return true }
        return now.timeIntervalSince(watchedAt) >= minimumGap
    }
}

/// `SimklRewatchStatus`: what Simkl answers about a session.
enum SimklRewatchStatus: String, Sendable {
    case active, closed, completed
    case firstWatch = "first_watch"
    case tooSoon = "too_soon"
    case notEligible = "not_eligible"
    case proRequired = "pro_required"
    case unknown

    /// `fromWire`: nil for no value, unknown for a value this app does not know.
    static func fromWire(_ value: String?) -> SimklRewatchStatus? {
        guard let normalized = value?.trimmingCharacters(in: .whitespaces).lowercased(), !normalized.isEmpty else { return nil }
        return SimklRewatchStatus(rawValue: normalized) ?? .unknown
    }
}
