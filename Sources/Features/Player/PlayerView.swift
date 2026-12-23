import SwiftUI
import AVKit
import AVFoundation
import Combine

/// Playback surface.
///
/// The Android app ships a bespoke overlay on top of ExoPlayer/libmpv. On tvOS the system
/// player is the better host: it owns the Siri Remote gestures, scrubbing preview, audio and
/// subtitle pickers, and Now Playing integration that users expect — reimplementing those in
/// SwiftUI would be strictly worse. Nuvio's own behaviour is layered on top: resume position,
/// progress persistence, custom metadata, and per-stream request headers.
struct PlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(LibraryStore.self) private var library
    @Environment(PartyStore.self) private var party
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    @Environment(AddonStore.self) private var addons
    @Environment(PluginStore.self) private var plugins
    @Environment(SimklAccountStore.self) private var simklAccount
    @Environment(MediaServerStore.self) private var mediaServers
    @Environment(SimklRewatchConsent.self) private var rewatchConsent

    /// End-of-film recommendations. Fetched once, a few percent before they are due, and
    /// dismissed for the rest of the session once the viewer sends them away.
    @State private var movieRecommendations: [MetaPreview] = []
    @State private var showsRecommendations = false
    @State private var fetchedRecommendations = false
    @State private var dismissedRecommendations = false

    let request: PlaybackRequest

    @State private var didScrobbleStart = false
    @State private var lastScrobbleProgress: Double = 0
    @State private var didReportMediaServerStart = false
    @State private var lastMediaServerReport: Date = .distantPast
    @State private var simklSessionActive = false
    /// Whether this playback sent Simkl a start, and where it began: what decides whether its stop
    /// may open a rewatch (`SimklRewatchPolicy.playbackHadSession`).
    @State private var simklHadPlaybackSession = false
    @State private var simklStartPercent: Double?
    /// The same pair for MDBList, which takes Simkl's session rule since 1.2.0-beta.8 (28513839e).
    @State private var mdbListHadPlaybackSession = false
    @State private var mdbListStartPercent: Double?
    @State private var mdbListSessionActive = false
    /// One prefetch per playback. See `prefetchNextEpisodeIfDue`.
    @State private var didPrefetchNextEpisode = false
    @State private var didSendTrackingStop = false
    /// Stremio `player` events for tracking addons. See `AddonPlayerEventState`.
    @State private var addonPlayerEvents = AddonPlayerEventState()
    @State private var addonPlayerEnded = false
    @State private var addonSeekResend: Task<Void, Never>?
    @State private var lastObservedPosition: Double?
    @State private var subtitles = SubtitleTrackController()
    /// AniSkip intervals are deliberately owned by the player rather than the detail screen:
    /// an episode can be started from Continue Watching, a deep link, or the stream picker.
    @State private var skipSegments: [SkipSegment] = []
    /// The two sources `skipSegments` is merged from, kept apart so either can arrive or change
    /// without losing the other. See `ChapterSkipSegments.merge`.
    @State private var apiSkipSegments: [SkipSegment] = []
    @State private var chapterSkipSegments: [SkipSegment] = []
    @State private var lastChapters: [PlayerChapter] = []
    @State private var skipLookupKey: String?
    @State private var dismissedSkipSegments: Set<String> = []
    @State private var playbackPosition: Double = 0
    @State private var playbackDuration: Double = 0
    /// The rate a party correction is asking for, or nil to leave the viewer's own speed alone.
    @State private var partyRate: Double?
    /// The loop that keeps this device in step with the party.
    @State private var partyLoop = PlayerPartyLoop()
    /// One line of party news over the picture — "only the host can control playback".
    @State private var partyMessage: String?
    @State private var partyMessageToken: UInt64 = 0
    /// The speed the viewer chose in the player, reported up so a party publishes the rate the
    /// room should run at rather than assuming 1×.
    @State private var viewerPlaybackRate: Double = 1
    /// True while a party correction is nudging the rate, which `PartySync` needs in order to
    /// stop at a tighter threshold than it started at.
    /// Both player backends consume this one-shot seek request and acknowledge it by clearing it.
    @State private var requestedSeek: Double?
    /// A one-shot pause command shared by AVPlayer and MPV. The still-watching prompt must
    /// freeze the episode; otherwise it can expire underneath the viewer while they decide.
    @State private var requestedPause: PlaybackTransportRequest?
    @State private var nextEpisodeCountdown: Int?
    @State private var didDeclineNextEpisode = false
    @State private var postPlayTask: Task<Void, Never>?
    @State private var isLoading = true
    /// The loading overlay covers the whole picture, so it belongs to the moment before the
    /// first frame and to nothing after it. Changing an audio or subtitle track makes mpv go
    /// briefly idle while it re-reads the stream; showing L10n.text("player.preparing", fallback: "Preparing stream") over that reads
    /// as the player having thrown the film away and started again.
    @State private var hasStartedPlayback = false
    /// Keeps a failing engine's last report from counting as a start. See `PlaybackStartLedger`.
    @State private var startLedger = PlaybackStartLedger()
    /// The pause card is not simply "paused is true". Android raises it a few seconds after a
    /// deliberate pause and hides the transport underneath it, because the two draw the same
    /// title in almost the same place — shown together they read as one title rendered twice,
    /// a few pixels apart.
    @State private var showsPauseOverlay = false
    @State private var pauseOverlayTask: Task<Void, Never>?
    @State private var pauseMetadata = PlayerPauseMetadata()
    @State private var isPaused = false
    /// What the engine underneath is drawing: its transport, and whether a panel is over the
    /// picture. Both host cards are placed against it — see `PlayerChromeState`.
    @State private var engineChrome = PlayerChromeState()
    /// The skip card's countdown has run out for the current segment. Reset when the segment
    /// changes; see `SkipSegmentVisibility`.
    @State private var skipAutoHidden = false
    /// Consecutive seeks driven from the skip card, and when the last one landed — the same
    /// reconstruction of Android's repeat count the transport's own scrubber does.
    @State private var skipCardSeekCount = 0
    @State private var skipCardSeekAt: Date = .distantPast
    @State private var skipCardSeekTarget: Double?
    /// Bumped when the skip card hands the remote back on a Up/Down press, so the transport
    /// comes up where the card was rather than leaving the viewer on bare picture.
    @State private var revealControlsRequest = 0
    @State private var parentalWarnings: [ParentalWarning] = []
    @State private var showsParentalGuide = false
    @State private var hasShownParentalGuide = false
    @State private var parentalGuideTask: Task<Void, Never>?
    @State private var consecutiveAutoAdvances = 0
    @State private var showsStillWatchingPrompt = false
    @State private var handledStillWatchingPrompt = false
    /// AVPlayer's transport menu can request a source change.  Keep the picker above the player
    /// instead of navigating back to the Sources route, just like the Android/iOS side panel.
    @State private var showsSourcePanel = false
    #if DEBUG
    @State private var showsPartyPanel = PartyHarness.opensPanel
    #else
    @State private var showsPartyPanel = false
    #endif

    /// When the audio route last changed under playback, and the observer that reports it.
    /// A pause that lands right after a route change was the route change's doing, not the
    /// viewer's — see `observePlaybackState`.
    @State private var routeChangedAt: Date?
    @State private var routeObserver: NSObjectProtocol?

    /// Which engine plays this source. The rules live in `PlayerEngineRouting`, where they are
    /// pure and tested; what is here is only the state they read.
    private var engineContext: PlayerEngineRouting.Context {
        PlayerEngineRouting.Context(
            setting: settings.player.internalPlayerEngine,
            // Android's in-player engine switch is a one-session override, not a settings change:
            // the viewer is fixing this file, not changing their default.
            sessionOverride: engineOverride ?? harnessEngine,
            refused: refusedEngines,
            availability: .init(
                aether: AetherEngineSupport.isAvailable, mpv: MPVEngineSupport.isAvailable
            ),
            // MKV and friends have no AVFoundation demuxer, so those files go elsewhere even when
            // the viewer left the engine there — an unplayable file is worse than a slower decode.
            isPlayableByAVFoundation: !MPVEngineSupport.requiresMPV(
                url: request.streamURL, filename: request.filename ?? request.streamName
            ),
            isDiscImage: PlayerEngineRouting.isDiscImage(url: request.streamURL, filename: request.filename),
            hasClearKeys: request.clearKeys?.nilIfBlank != nil
        )
    }

    private var resolvedEngine: InternalPlayerEngine {
        PlayerEngineRouting.engine(for: engineContext)
    }

    /// The UI-test harness names the surface it drives, so moving the default engine cannot
    /// silently move what those tests are testing. nil in a shipping build.
    private var harnessEngine: InternalPlayerEngine? {
        #if DEBUG
        PlayerHarness.request() == nil ? nil : PlayerHarness.engine
        #else
        nil
        #endif
    }

    /// What the in-player engine button switches to: the next engine this build has, in the
    /// preference order, wrapping round. nil when there is only one, which takes the control out
    /// of the transport rather than offering one that explains itself away.
    private func nextEngine() -> InternalPlayerEngine? {
        let available = PlayerEngineRouting.preferenceOrder.filter { engineContext.availability.has($0) }
        guard available.count > 1 else { return nil }
        guard let index = available.firstIndex(of: resolvedEngine) else {
            return available.first { $0 != resolvedEngine }
        }
        return available[(index + 1) % available.count]
    }

    /// Engines that have refused *this* source. Port of Android's
    /// `auto_switch_internal_player_on_error`: a debrid link usually carries no extension, so
    /// container sniffing alone cannot tell an MKV from an MP4 and the refusal is the only
    /// reliable signal. Without this the viewer just gets a blank "no entry" screen.
    ///
    /// A set rather than the boolean this was, because with three engines the question stopped
    /// being "did we fall back" and became "which ones are spent".
    @State private var refusedEngines: Set<InternalPlayerEngine> = []
    /// Set by the in-player engine button, and cleared only by leaving playback.
    @State private var engineOverride: InternalPlayerEngine?
    /// An engine's refusal, once there is nowhere left to hand the stream to.
    @State private var playbackError: String?
    /// The search for the next matching source after this one failed (`SourceFallback`).
    @State private var sourceFallbackTask: Task<Void, Never>?
    /// The search for a fresh link to the same source (`ExpiredLinkRefresh`), and the link it
    /// was started for: each failed link is refreshed at most once.
    @State private var linkRefreshTask: Task<Void, Never>?
    @State private var linkRefreshAttemptedURL: String?

    /// Another source, or a fresh link to this one, is being fetched: the cover stays up and the
    /// engine's error stays off screen.
    private var isRecoveringSource: Bool { sourceFallbackTask != nil || linkRefreshTask != nil }
    /// Recreating only the engine's subtree gives a failed demuxer/decoder one clean retry while
    /// the full-screen player, its source request and its navigation context remain mounted.
    @State private var engineSessionGeneration = 0
    @State private var automaticRecoveryAttempts = 0
    /// A recovery remount must resume from the live playhead, not the older library checkpoint.
    /// `requestedSeek` alone is too early for a newly-created MPV handle and can be consumed
    /// before `loadfile` completes.
    @State private var recoveryResumePosition: Double?
    /// A percent-only resume not yet placed on this stream (`WatchProgress.percentOnly`): the
    /// fraction, and the target once the duration made one. Until it is reached nothing is saved,
    /// so the tracker's point cannot be replaced by the first seconds of the file.
    @State private var percentResume: (fraction: Double, target: Double?)?
    @State private var didSeedPercentResume = false

    var body: some View {
        Group {
            switch resolvedEngine {
            case .aether: aetherPlayer
            case .mpv: mpvPlayer
            case .exoplayer: avPlayer
            }
        }
        .ignoresSafeArea()
        .task {
            consecutiveAutoAdvances = PlaybackSessionStore.shared.consumeAutoAdvance(for: request.videoId)
            // Set before the track loads, so cues are never drawn unfiltered for a frame first.
            subtitles.stripsSDH = settings.subtitleStyle.stripsSDH
            #if DEBUG
            if let staged = PlayerHarness.skipSegments() { skipSegments = staged }
            // Straight into the real state rather than a parallel branch, so what a screenshot
            // shows is the card the viewer gets — focus handling included, which is the part
            // that only exists at runtime.
            if PlayerHarness.stagesUpNext { nextEpisodeCountdown = 5 }
            #endif
            await loadSubtitles()
            await loadParentalGuide()
            await loadPauseMetadata()
        }
        // Changing the setting mid-film re-filters what is loaded rather than refetching it.
        .onChange(of: settings.subtitleStyle.stripsSDH) { _, strips in
            subtitles.stripsSDH = strips
        }
        // Held for the whole presentation. tvOS keeps itself awake for a system video
        // controller, but the MPV surface is a Metal layer it knows nothing about: without
        // this, Settings -> General -> Sleep After applies during a film exactly as it would to
        // a menu left on screen, and the television sleeps mid-episode.
        .onAppear {
            PlaybackWakeLock.acquire()
            routeObserver = PlaybackAudioSession.observeRouteChanges { routeChangedAt = Date() }
        }
        .onDisappear {
            scrobbleStop()
            if let routeObserver { PlaybackAudioSession.endObserving(routeObserver) }
            routeObserver = nil
            PlaybackWakeLock.release()
            postPlayTask?.cancel()
            parentalGuideTask?.cancel()
            pauseOverlayTask?.cancel()
            addonSeekResend?.cancel()
        }
        .onChange(of: scenePhase) { _, phase in
            // Coming back from the background can clear the flag underneath us.
            if phase == .active { PlaybackWakeLock.reassert() }
            // The chrome writes its position on the same change; the hop lets that land first,
            // so the flush carries it rather than the previous tick.
            if phase == .background {
                Task { library.flushProgress() }
                backgroundCompletionStop()
            }
        }
        // Ten seconds of the card being the only thing on screen, then it steps aside — Android's
        // `SKIP_INTRO_AUTO_HIDE_TIMEOUT_MS`. The countdown is bound to a state that stops running
        // whenever the transport is up, so time spent reading the controls never counts against
        // it, and on the MPV engine a pause does not quietly burn it down (pausing raises the
        // transport there and nothing lowers it again).
        .task(id: skipCountdownKey) {
            guard SkipSegmentVisibility.runsAutoHideCountdown(skipVisibility) else { return }
            try? await Task.sleep(for: .seconds(SkipSegmentVisibility.autoHideTimeout))
            guard !Task.isCancelled else { return }
            skipAutoHidden = true
        }
        .task(id: "\(request.id)|\(hasStartedPlayback)") { await watchSourceStartup() }
        .onDisappear {
            sourceFallbackTask?.cancel()
            linkRefreshTask?.cancel()
        }
        .task(id: recoveryWatchdogKey) {
            let state = recoveryState
            guard let timeout = PlayerRecoveryPolicy.timeout(for: state) else { return }
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled,
                  PlayerRecoveryPolicy.timeout(for: recoveryState) != nil
            else { return }
            recoverPlayback(automatic: true)
        }
        // A new segment starts its own life: an outro should not arrive already spent because
        // the intro's countdown ran out an hour ago.
        // Keyed on the kind, not the segment: chapters replacing a provider's intro mid-segment is
        // the same intro to the viewer, and restarting the countdown made the card reappear.
        .onChange(of: activeSkipSegment?.kind) { _, _ in skipAutoHidden = false }
        // A command from the room, while this device is paused.
        //
        // The loop is driven by the engine's position, and a paused engine publishes none — so a
        // member who paused with the party would never see it start again. This is the push that
        // the tick cannot provide.
        .onChange(of: party.playback?.seq) { _, _ in
            syncWithPartyIfNeeded(position: playbackPosition, duration: playbackDuration)
        }
        // Somebody shared a link: open it, so the party is watching the same file rather than
        // the same title from four different sources.
        .onChange(of: party.sharedStream) { _, stream in
            guard let stream else { return }
            adoptSharedStream(stream)
        }
        // A panel covers the picture, so the pause card has nothing to say and nowhere to say
        // it. Reported: pausing and then opening the subtitle chooser raised "You are watching"
        // over the list a few seconds later, because the countdown only ever asked whether
        // playback was stopped.
        .onChange(of: engineChrome.panelOpen) { _, open in
            if open {
                dismissPauseOverlay()
            } else {
                schedulePauseOverlay(paused: isPaused)
            }
        }
        // mpv only knows a stream is live once its window has grown, by which time the first
        // ticks have written a resume point. That row is withdrawn here rather than left on
        // Continue Watching pointing past the end of a window that has moved on.
        .onChange(of: engineChrome.isLive) { _, live in
            guard live, library.progress(forVideoId: request.videoId) != nil else { return }
            library.clearProgress(videoId: request.videoId)
        }
        .onChange(of: engineChrome.chapters) { _, chapters in
            adoptChapterSkipSegments(chapters)
        }
    }

    /// The layers the host draws over playback that hold focus themselves. The player has to
    /// know: while one is up it must not claim the remote back, or the viewer cannot reach the
    /// Skip button, and the countdown card cannot be answered.
    private var hasFocusableOverlay: Bool {
        skipCardClaimsFocus || nextEpisodeCountdown != nil
            || showsStillWatchingPrompt || showsSourcePanel || showsPartyPanel
    }

    @ViewBuilder
    private var aetherPlayer: some View {
        #if canImport(PlayerEngineKit)
        ZStack {
            AetherPlayerView(
                request: request,
                resumeAt: recoveryResumePosition ?? resumePosition,
                subtitleStyle: settings.subtitleStyle,
                audioLanguages: audioLanguagePreference,
                subtitleLanguages: settings.subtitleTrackLanguages,
                frameRateMatchingMode: settings.player.frameRateMatchingMode,
                addonCues: subtitles.cues,
                addonCueClock: subtitles.cueClock,
                onSubtitleDelayChange: { subtitles.delay = $0 },
                seekTarget: requestedSeek,
                onSeekApplied: { requestedSeek = nil },
                pauseRequest: requestedPause,
                onPauseApplied: { requestedPause = nil },
                partyRate: partyRate,
                revealControlsRequest: revealControlsRequest,
                onChooseEpisode: request.contentType == "series" ? chooseEpisode : nil,
                onPlayNextEpisode: request.nextUp == nil ? nil : playNextEpisodeNow,
                onSwitchEngine: nextEngine().map { next in { engineOverride = next } },
                isPartyActive: party.isActive,
                onViewerSpeedChange: { viewerPlaybackRate = $0 },
                onShowParty: party.isAvailable || party.isActive
                    ? { showsPartyPanel = true } : nil,
                showsPauseOverlay: showsPauseOverlay,
                hasOpenPrompt: showsPauseOverlay || nextEpisodeCountdown != nil || showsStillWatchingPrompt,
                onDismissPrompt: dismissTransientPrompt,
                hasFocusableOverlay: hasFocusableOverlay,
                onChromeChange: { engineChrome = $0 },
                onPlaybackTime: observePlaybackTime,
                onPlaybackState: { paused, loading in
                    observePlaybackState(paused: paused, loading: loading)
                },
                // Unlike the other two, this engine knows whether another one is worth trying: it
                // reads the origin's HTTP answer, so it can tell a refusal from a file mpv opens.
                onPlaybackFailure: { reason, invitesAnotherEngine in
                    handleEngineFailure(reason, invitesAnotherEngine: invitesAnotherEngine)
                },
                onProgress: { position, duration, completed in
                    observePlaybackTime(position, duration)
                    persist(position: position, duration: duration, completed: completed)
                    scrobble(position: position, duration: duration)
                    simklScrobble(position: position, duration: duration)
                    mdbListScrobble(position: position, duration: duration)
                    reportMediaServerProgress(position: position, isPaused: isPaused)
                    prefetchNextEpisodeIfDue(position: position, duration: duration)
                    advanceIfDue(position: position, duration: duration)
                    offerRecommendationsIfDue(position: position, duration: duration)
                },
                onFinished: {
                    persist(position: 0, duration: 0, completed: true)
                    scrobbleStop(progressPercent: 100)
                    advanceToNextEpisode()
                    dismiss()
                },
                onPlaybackError: { message in
                    startLedger.engineFailed(session: engineSessionKey)
                    _ = recoverSource(after: message)
                },
                holdsPlaybackError: isRecoveringSource
            )
            .id(engineSessionGeneration)

            skipSegmentCard

            postPlayOverlay
            movieRecommendationsOverlay
            stillWatchingOverlay
            playerStatusOverlay

            if let playbackError {
                ErrorStateView(message: playbackError) { retryOnAnotherEngine() }
                    .background(.black.opacity(0.85))
            }

            if showsSourcePanel {
                InPlayerSourcesPanel(request: request) { showsSourcePanel = false }
            }

            if showsPartyPanel {
                InPlayerPartyPanel(
                    media: partyMedia,
                    stream: partyStream,
                    isBehind: partyLoop.isBehind,
                    onCatchUp: { partyLoop.catchUp(); showsPartyPanel = false }
                ) { showsPartyPanel = false }
            }
        }
        .animation(NuvioMotion.quickTween, value: visibleSkipSegment?.id)
        #else
        mpvPlayer
        #endif
    }

    @ViewBuilder
    private var mpvPlayer: some View {
        #if canImport(Libmpv)
        ZStack {
            MPVPlayerView(
                request: request,
                resumeAt: recoveryResumePosition ?? resumePosition,
                resumeFraction: recoveryResumePosition == nil ? resumeFraction : nil,
                verboseLogging: settings.player.verboseLoggingEnabled,
                hardwareDecoding: settings.player.mpvHardwareDecodeMode,
                audioOutput: settings.player.mpvAudioOutput,
                audioChannels: settings.player.audioOutputChannels,
                audioMix: settings.playerAudioMix,
                audioLanguages: audioLanguagePreference,
                subtitleLanguages: settings.subtitleTrackLanguages,
                prefersForcedSubtitles: settings.player.subtitleUseForcedSubtitles,
                hdrPeakDetection: settings.player.hdrPeakDetection,
                subtitleStyle: settings.subtitleStyle,
                addonCues: subtitles.cues,
                addonCueClock: subtitles.cueClock,
                // One viewer-facing number, two renderers: mpv's `sub-delay` moves the tracks mpv
                // draws, `subtitles.delay` moves the addon track this process draws. The engine
                // applies its own half and reports the number here, so the two cannot drift.
                onSubtitleDelayChange: { subtitles.delay = $0 },
                seekTarget: requestedSeek,
                onSeekApplied: { requestedSeek = nil },
                pauseRequest: requestedPause,
                onPauseApplied: { requestedPause = nil },
                partyRate: partyRate,
                revealControlsRequest: revealControlsRequest,
                onChooseEpisode: request.contentType == "series" ? chooseEpisode : nil,
                onPlayNextEpisode: request.nextUp == nil ? nil : playNextEpisodeNow,
                onSwitchEngine: nextEngine().map { next in { engineOverride = next } },
                isPartyActive: party.isActive,
                onViewerSpeedChange: { viewerPlaybackRate = $0 },
                onShowParty: party.isAvailable || party.isActive
                    ? { showsPartyPanel = true } : nil,
                showsPauseOverlay: showsPauseOverlay,
                hasOpenPrompt: showsPauseOverlay || nextEpisodeCountdown != nil || showsStillWatchingPrompt,
                onDismissPrompt: dismissTransientPrompt,
                hasFocusableOverlay: hasFocusableOverlay,
                onChromeChange: { engineChrome = $0 },
                onPlaybackTime: observePlaybackTime,
                onPlaybackState: { paused, loading in
                    observePlaybackState(paused: paused, loading: loading)
                },
                onPlaybackFailure: { _ in recoverPlayback(automatic: false) },
                onProgress: { position, duration, completed in
                    observePlaybackTime(position, duration)
                    persist(position: position, duration: duration, completed: completed)
                    scrobble(position: position, duration: duration)
                    simklScrobble(position: position, duration: duration)
                    mdbListScrobble(position: position, duration: duration)
                    reportMediaServerProgress(position: position, isPaused: isPaused)
                    prefetchNextEpisodeIfDue(position: position, duration: duration)
                    advanceIfDue(position: position, duration: duration)
                    offerRecommendationsIfDue(position: position, duration: duration)
                },
                onFinished: {
                    persist(position: 0, duration: 0, completed: true)
                    scrobbleStop(progressPercent: 100)
                    advanceToNextEpisode()
                    dismiss()
                },
                onPlaybackError: { message in
                    startLedger.engineFailed(session: engineSessionKey)
                    _ = recoverSource(after: message)
                },
                holdsPlaybackError: isRecoveringSource
            )
            .id(engineSessionGeneration)

            skipSegmentCard

            postPlayOverlay
            movieRecommendationsOverlay
            stillWatchingOverlay
            playerStatusOverlay

            if showsSourcePanel {
                InPlayerSourcesPanel(request: request) { showsSourcePanel = false }
            }

            if showsPartyPanel {
                InPlayerPartyPanel(
                    media: partyMedia,
                    stream: partyStream,
                    isBehind: partyLoop.isBehind,
                    onCatchUp: { partyLoop.catchUp(); showsPartyPanel = false }
                ) { showsPartyPanel = false }
            }
        }
        .animation(NuvioMotion.quickTween, value: visibleSkipSegment?.id)
        #else
        avPlayer
        #endif
    }

    private var avPlayer: some View {
        ZStack {
            AVPlayerContainer(
                request: request,
                resumeAt: recoveryResumePosition ?? resumePosition,
                subtitleStyle: settings.subtitleStyle,
                subtitleTracks: subtitles.available,
                subtitleOrganization: settings.player.subtitleOrganizationMode,
                selectedSubtitle: subtitles.selected,
                onSelectSubtitle: { choice in
                    subtitles.select(choice)
                    settings.trackPreference.rememberSubtitle(
                        choice.map(TrackMemory.remembered(addon:)) ?? .disabled,
                        forContentId: request.contentId
                    )
                },
                seekTarget: requestedSeek,
                onSeekApplied: { requestedSeek = nil },
                pauseRequest: requestedPause,
                onPauseApplied: { requestedPause = nil },
                onChooseSource: request.sourceRequest == nil ? nil : { showsSourcePanel = true },
                onSwitchEngine: nextEngine().map { next in { engineOverride = next } },
                frameRateMatchingMode: settings.player.frameRateMatchingMode,
                audioLanguages: audioLanguagePreference,
                onPlaybackState: { paused, loading in
                    observePlaybackState(paused: paused, loading: loading)
                },
                onTick: { position, duration in
                    subtitles.currentTime = position
                    observePlaybackTime(position, duration)
                },
                onProgress: { position, duration, completed in
                    observePlaybackTime(position, duration)
                    persist(position: position, duration: duration, completed: completed)
                    scrobble(position: position, duration: duration)
                    simklScrobble(position: position, duration: duration)
                    mdbListScrobble(position: position, duration: duration)
                    reportMediaServerProgress(position: position, isPaused: isPaused)
                    prefetchNextEpisodeIfDue(position: position, duration: duration)
                    advanceIfDue(position: position, duration: duration)
                    offerRecommendationsIfDue(position: position, duration: duration)
                },
                onFailed: { handleEngineFailure($0) },
                onChromeChange: { engineChrome = $0 },
                onFinished: {
                    persist(position: 0, duration: 0, completed: true)
                    scrobbleStop(progressPercent: 100)
                    advanceToNextEpisode()
                    dismiss()
                }
            )

            // No seek readout on this path — it belongs to the hidden-controls seek, which is the
            // MPV surface's own, and AVKit draws its own transport here.
            SubtitleOverlay(
                cues: subtitles.activeCues,
                style: settings.subtitleStyle,
                obstructions: .init(controls: engineChrome.controlsVisible)
            )

            skipSegmentCard

            postPlayOverlay
            movieRecommendationsOverlay
            stillWatchingOverlay
            playerStatusOverlay

            if let playbackError {
                ErrorStateView(message: playbackError) { retryOnAnotherEngine() }
                    .background(.black.opacity(0.85))
            }
        }
        .animation(NuvioMotion.quickTween, value: visibleSkipSegment?.id)
    }

    /// Android's `auto_switch_internal_player_on_error`, generalised to three engines: a debrid
    /// link usually carries no extension, so container sniffing cannot tell an MKV from an MP4 and
    /// a refusal is the only reliable signal. The silent hand-off applies to a stream that landed
    /// on an engine by that guess — when the viewer pressed the engine button themselves,
    /// switching away without a word would read as the button doing nothing, so the failure is
    /// named instead.
    ///
    /// - Parameter invitesAnotherEngine: false for a failure no engine would survive — an origin
    ///   answering 401/403, a rate-limited one, a certificate the host declined. Only the engine
    ///   that reads the origin's status can tell; the others say `true` and mean "I cannot know".
    /// Upstream's order: a link that has likely expired is fetched again before anything else
    /// is tried on it, then the next matching source, then another engine.
    private func handleEngineFailure(_ reason: String?, invitesAnotherEngine: Bool = true) {
        guard playbackError == nil else { return }
        let message = reason?.nilIfBlank ?? L10n.text("player.error_playback_failed")
        if recoverSource(after: message) { return }
        let failed = resolvedEngine
        if PlayerEngineRouting.fallback(
            after: failed,
            context: engineContext,
            invitesAnotherEngine: invitesAnotherEngine,
            automaticSwitchEnabled: settings.player.autoSwitchInternalPlayerOnError
        ) != nil {
            refusedEngines.insert(failed)
            return
        }
        playbackError = message
    }

    /// True when a fresh link or another source is being fetched instead of showing the error.
    private func recoverSource(after message: String) -> Bool {
        tryRefreshExpiredLink(after: message) || tryFallbackToNextSource(after: message)
    }

    /// Shown once nothing else is being tried: mpv and AetherEngine draw their own error card
    /// when the hold is released; the AVFoundation path has only this one.
    private func showRecoveryFailure(_ message: String) {
        if resolvedEngine == .exoplayer { playbackError = message }
    }

    // MARK: Expired links

    private func tryRefreshExpiredLink(after message: String) -> Bool {
        if linkRefreshTask != nil { return true }
        let failedURL = request.streamURL
        guard !failedURL.isEmpty, let sourceRequest = request.sourceRequest else { return false }
        let fromLinkCache = request.autoSelection?.fromLinkCache == true
        guard fromLinkCache || ExpiredLinkRefresh.hasLikelyExpiringCredentials(failedURL),
              linkRefreshAttemptedURL != failedURL
        else { return false }
        linkRefreshAttemptedURL = failedURL
        let expected = ExpiredLinkRefresh.Identity(
            addonName: request.sourceAddonName,
            streamName: request.streamName,
            infoHash: request.autoSelection?.currentInfoHash,
            filename: request.filename,
            bingeGroup: request.sourceBingeGroup
        )
        linkRefreshTask = Task {
            await runLinkRefresh(sourceRequest: sourceRequest, failedURL: failedURL, expected: expected, message: message)
        }
        return true
    }

    /// Fetches the playing source again from its addon, resolving debrid anew, and continues
    /// from the saved position.
    private func runLinkRefresh(
        sourceRequest: StreamRequest, failedURL: String, expected: ExpiredLinkRefresh.Identity, message: String
    ) async {
        LastStreamLinkStore.remove(contentType: request.contentType, videoId: request.videoId)
        let model = StreamsViewModel()
        // Asked anew, past the addon cache: the cached answer is where the stale link came from.
        let search = Task {
            await model.load(request: sourceRequest, addonStore: addons, settings: settings, forceRefresh: true)
        }
        defer { search.cancel() }

        var candidate: Stream?
        var polls = 0
        while polls < ExpiredLinkRefresh.pollCount, !Task.isCancelled {
            candidate = ExpiredLinkRefresh.candidate(in: model.orderedStreams, failedURL: failedURL, expected: expected)
            if candidate != nil || (!model.isLoading && !model.groups.isEmpty) { break }
            try? await Task.sleep(for: ExpiredLinkRefresh.pollInterval)
            polls += 1
        }
        guard !Task.isCancelled else { return }

        if let candidate,
           case .success(let url) = await model.playableURL(for: candidate, settings: settings),
           url != failedURL {
            var playback = request.replacingSource(with: candidate, url: url)
            if var state = playback.autoSelection {
                state.triedKeys.insert(SourceFallback.urlKey(url))
                state.fromLinkCache = false
                state.currentInfoHash = candidate.effectiveInfoHash
                playback.autoSelection = state
            }
            router.play(playback)
            return
        }
        linkRefreshTask = nil
        if !tryFallbackToNextSource(after: message) { showRecoveryFailure(message) }
    }

    // MARK: Source fallback

    /// Upstream's `tryFallbackToNextSourceAfterError` (1.2.0-beta.1): when the auto-selected
    /// source fails before its first frame, quietly plays the next source auto-play would pick,
    /// up to "Sources to try on failure". Never a source the viewer picked, and never alongside
    /// the engine switch on error.
    ///
    /// Returns true when a fallback is running and the error must not be shown yet.
    private func tryFallbackToNextSource(after message: String) -> Bool {
        if sourceFallbackTask != nil { return true }
        guard settings.player.streamAutoPlayFallbackActive, !hasStartedPlayback,
              var state = request.autoSelection, let sourceRequest = request.sourceRequest
        else { return false }
        guard state.attempts < settings.player.streamAutoPlayFallbackMaxSources else {
            // The last source tried may have been saved for reuse when it started; it failed.
            LastStreamLinkStore.remove(contentType: request.contentType, videoId: request.videoId)
            return false
        }
        state.triedKeys.insert(SourceFallback.urlKey(request.streamURL))
        sourceFallbackTask = Task { await runSourceFallback(state: state, sourceRequest: sourceRequest, message: message) }
        return true
    }

    private func runSourceFallback(state: SourceFallbackState, sourceRequest: StreamRequest, message: String) async {
        var state = state
        let maxSources = settings.player.streamAutoPlayFallbackMaxSources
        let model = StreamsViewModel()
        if settings.player.pluginsEnabled {
            model.pluginScrapers = plugins.enabledScrapers
            model.groupPluginsByRepository = settings.player.groupPluginStreamsByRepository
            model.pluginRepositoryNames = Dictionary(
                plugins.repositories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }
            )
        }
        // A fresh search that answers from the addon cache, so what the source screen already
        // found is reused rather than asked for again.
        let search = Task { await model.load(request: sourceRequest, addonStore: addons, settings: settings) }
        defer { search.cancel() }
        let scope = StreamFilterEngine.AutoPlayScope.current(settings: settings, addons: addons)

        var polls = 0
        while state.attempts < maxSources, !Task.isCancelled {
            let next = SourceFallback.nextCandidate(
                from: model.orderedStreams,
                triedKeys: state.triedKeys,
                failedAddonName: request.sourceAddonName,
                failedInfoHash: state.currentInfoHash
            ) { untried in
                StreamFilterEngine.autoPlayCandidate(
                    from: untried,
                    attributes: model.attributes,
                    mode: settings.player.streamAutoPlayMode,
                    scope: scope,
                    regex: settings.player.streamAutoPlayRegex,
                    preferredQuality: settings.player.autoPlayPreferredQuality,
                    cacheStates: model.cacheStates
                )
            }
            guard let next else {
                if !model.isLoading || polls >= SourceFallback.pollCount { break }
                try? await Task.sleep(for: SourceFallback.pollInterval)
                polls += 1
                continue
            }
            state.triedKeys.insert(SourceFallback.key(for: next))
            state.attempts += 1
            guard case .success(let url) = await model.playableURL(for: next, settings: settings),
                  url != request.streamURL
            else { continue }

            var playback = request.replacingSource(with: next, url: url)
            state.triedKeys.insert(SourceFallback.urlKey(url))
            state.currentInfoHash = next.effectiveInfoHash
            state.fromLinkCache = false
            playback.autoSelection = state
            router.play(playback)
            return
        }
        guard !Task.isCancelled else { return }

        // The last source that failed may have been saved for reuse.
        LastStreamLinkStore.remove(contentType: request.contentType, videoId: request.videoId)
        sourceFallbackTask = nil
        showRecoveryFailure(message)
    }

    /// `scheduleSourceStartupTimeout`: a source that shows no first frame within "Time for a
    /// source to start" counts as failed. The last source allowed keeps loading, as it would
    /// without the fallback.
    private func watchSourceStartup() async {
        guard settings.player.streamAutoPlayFallbackActive, let state = request.autoSelection,
              !hasStartedPlayback
        else { return }
        let seconds = settings.player.streamAutoPlayFallbackStartupTimeoutSeconds
        guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
        guard !hasStartedPlayback, playbackError == nil, scenePhase == .active,
              state.attempts < settings.player.streamAutoPlayFallbackMaxSources
        else { return }
        _ = tryFallbackToNextSource(after: L10n.format(
            "player.error_source_startup_timeout",
            fallback: "The source did not start within %@ seconds.",
            "\(seconds)"
        ))
    }

    /// The retry on an error card: hand the source to whichever engine has not had it yet.
    private func retryOnAnotherEngine() {
        playbackError = nil
        let failed = resolvedEngine
        guard let next = PlayerEngineRouting.fallback(
            after: failed,
            context: PlayerEngineRouting.Context(
                setting: engineContext.setting,
                sessionOverride: nil,
                refused: engineContext.refused,
                availability: engineContext.availability,
                isPlayableByAVFoundation: engineContext.isPlayableByAVFoundation,
                hasClearKeys: engineContext.hasClearKeys
            ),
            invitesAnotherEngine: true,
            automaticSwitchEnabled: true
        ) else {
            dismiss()
            return
        }
        engineOverride = next
    }

    private var recoveryState: PlayerRecoveryPolicy.State {
        PlayerRecoveryPolicy.State(
            isLoading: isLoading,
            hasStartedPlayback: hasStartedPlayback,
            isPaused: isPaused,
            panelOpen: engineChrome.panelOpen || showsSourcePanel || showsPartyPanel,
            promptOpen: nextEpisodeCountdown != nil || showsStillWatchingPrompt,
            automaticAttempts: automaticRecoveryAttempts
        )
    }

    /// One engine's attempt at this source: a switch of engine, or a reload, is another.
    private var engineSessionKey: String {
        "\(resolvedEngine.rawValue)|\(engineSessionGeneration)"
    }

    private var recoveryWatchdogKey: String {
        [
            resolvedEngine.rawValue,
            isLoading.description,
            hasStartedPlayback.description,
            isPaused.description,
            recoveryState.panelOpen.description,
            recoveryState.promptOpen.description,
            String(automaticRecoveryAttempts),
            String(engineSessionGeneration)
        ].joined(separator: "|")
    }

    private func recoverPlayback(automatic: Bool) {
        if automatic {
            guard automaticRecoveryAttempts < PlayerRecoveryPolicy.automaticAttemptLimit else { return }
            automaticRecoveryAttempts += 1
        }
        recoveryResumePosition = playbackPosition > 1 ? playbackPosition : nil
        playbackError = nil

        let failed = resolvedEngine
        // AVFoundation cannot retry its way out of a source it has no demuxer for, so there the
        // recovery is another engine. The other two own their own pipelines and get one clean
        // remount instead, which keeps the source request and the navigation context mounted.
        if failed == .exoplayer,
           let next = PlayerEngineRouting.fallback(
               after: failed, context: engineContext,
               invitesAnotherEngine: true, automaticSwitchEnabled: true
           ) {
            // An explicit session override otherwise wins over `refusedEngines` in
            // `resolvedEngine` and makes the watchdog look as if it retried while doing nothing.
            // Keep the override semantics, but point it at the recovery engine.
            if engineOverride != nil {
                engineOverride = next
            } else {
                refusedEngines.insert(failed)
            }
        } else {
            engineSessionGeneration += 1
        }
    }

    // MARK: External subtitles

    /// Addon-supplied tracks. The picker lives in the transport bar; a preferred language is
    /// switched on straight away so the viewer does not have to open it every episode.
    /// The viewer's audio languages, led by the one remembered for this title. Every engine
    /// then starts on it without a visible switch; on mpv and AetherEngine the chrome still
    /// matches the exact track (`TrackMemory.match`), which a language alone cannot name.
    private var audioLanguagePreference: [String] {
        let remembered = settings.trackPreference.memory(forContentId: request.contentId)?.audio?.language
        guard let remembered = remembered?.nilIfBlank else { return settings.audioTrackLanguages }
        return [remembered] + settings.audioTrackLanguages.filter {
            MediaLanguage.normalise($0) != MediaLanguage.normalise(remembered)
        }
    }

    private func loadSubtitles() async {
        let ordered = SubtitleSelector.order(
            request.subtitles,
            preferred: settings.subtitleOrderLanguages.preferred,
            secondary: settings.subtitleOrderLanguages.secondary,
            onlyPreferred: settings.player.subtitleShowOnlyPreferredLanguages
        )
        subtitles.available = ordered

        // The title's remembered subtitle first, by upstream's rule for addon subtitles: the
        // exact addon and id, or nothing — a looser match must not beat the normal choice.
        switch settings.trackPreference.memory(forContentId: request.contentId)?.subtitle {
        case .addon(let id, _, _, let addonName):
            if subtitles.selected == nil,
               let match = ordered.first(where: { $0.id == id && ($0.addonName ?? "") == addonName }) {
                subtitles.select(match)
            }
        case .disabled:
            return
        default:
            break
        }

        if subtitles.selected == nil,
           let automatic = SubtitleSelector.autoSelection(
               ordered,
               // Resolved, not raw: the stored value may be the `device` placeholder, which
               // matches no track's language tag and would silently select nothing.
               preferred: settings.subtitleTrackLanguages.first ?? "",
               // The track mpv will pick, which is what decides whether a full subtitle track
               // would be repeating dialogue the viewer can already understand.
               audioLanguage: settings.audioTrackLanguages.first,
               useForced: settings.player.subtitleUseForcedSubtitles
           ) {
            subtitles.select(automatic)
        }
    }

    // MARK: - Intro / outro skipping

    private var activeSkipSegment: SkipSegment? {
        guard settings.player.skipIntroEnabled else { return nil }
        return skipSegments.first { segment in
            PostCreditsScene.offersCard(segment)
                && playbackPosition >= segment.start && playbackPosition < segment.end
                && !dismissedSkipSegments.contains(segment.id)
        }
    }

    /// Whether the active card lands on a scene rather than on the end of the film.
    private var skipTargetsPostCredits: Bool {
        guard let segment = activeSkipSegment else { return false }
        return PostCreditsScene.following(
            segment, in: skipSegments, durationSeconds: playbackDuration
        ) != nil
    }

    private var skipVisibility: SkipSegmentVisibility.State {
        SkipSegmentVisibility.State(
            hasActiveSegment: activeSkipSegment != nil,
            autoHidden: skipAutoHidden,
            controlsVisible: engineChrome.controlsVisible,
            panelOpen: engineChrome.panelOpen || showsSourcePanel || showsPartyPanel,
            promptOpen: nextEpisodeCountdown != nil || showsStillWatchingPrompt
        )
    }

    /// The segment the card is actually drawn for, which is not simply the one playback is
    /// inside: it hides behind a panel, and it steps aside once its countdown has run.
    private var visibleSkipSegment: SkipSegment? {
        SkipSegmentVisibility.showsCard(skipVisibility) ? activeSkipSegment : nil
    }

    private var skipCardClaimsFocus: Bool {
        SkipSegmentVisibility.claimsFocus(skipVisibility)
    }

    /// What restarts the auto-hide countdown: a different segment, or the card becoming the only
    /// thing on screen again after the transport went down.
    ///
    /// Upstream resumes from the time that was left; this starts the ten seconds over. The
    /// difference only shows after the viewer has raised and lowered the transport mid-segment,
    /// and giving them the full countdown back is the friendlier of the two answers — it is also
    /// what the strip along the card's bottom edge draws, so the two never disagree.
    private var skipCountdownKey: String {
        let running = SkipSegmentVisibility.runsAutoHideCountdown(skipVisibility)
        return "\(activeSkipSegment?.kind.rawValue ?? "-")|\(running)"
    }

    @ViewBuilder
    private var skipSegmentCard: some View {
        if let segment = visibleSkipSegment {
            SkipSegmentButton(
                segment: segment,
                targetsPostCredits: skipTargetsPostCredits,
                claimsFocus: skipCardClaimsFocus,
                showsCountdown: SkipSegmentVisibility.runsAutoHideCountdown(skipVisibility),
                action: { skip(segment) },
                onDismiss: {
                    skipAutoHidden = true
                    revealControlsRequest += 1
                },
                onSeek: seekFromSkipCard
            )
            .padding(.leading, NuvioTheme.layout.tvSafeHorizontal)
            // Clear the transport bar while remaining reachable with the Siri Remote when the
            // system controls are hidden.
            .padding(.bottom, dp(116))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottomLeading)))
        }
    }

    /// Left and Right while the skip card holds the remote.
    ///
    /// The card is not modal — Android lets you keep steering while it is up — but on tvOS
    /// whatever holds focus is the only thing that receives a press, and a card is not a
    /// scrubber. So it forwards them here, through the same acceleration table the transport's
    /// own progress bar uses, and a held direction crosses the opening rather than nudging it.
    private func seekFromSkipCard(forward: Bool) {
        let now = Date()
        let isRepeat = now.timeIntervalSince(skipCardSeekAt) <= PlayerScrubRates.repeatWindow
        skipCardSeekCount = isRepeat ? skipCardSeekCount + 1 : 0
        skipCardSeekAt = now
        // Chained off the last target while the presses keep coming: the engine's own clock has
        // not caught up to the previous seek yet, so basing each press on it would stand still.
        let base = isRepeat ? (skipCardSeekTarget ?? playbackPosition) : playbackPosition
        let target = max(0, base + PlayerScrubRates.delta(forRepeatCount: skipCardSeekCount, forward: forward))
        skipCardSeekTarget = target
        requestedSeek = target
    }

    /// L10n.text("player.skip_automatically", fallback: "Skip automatically") for the kinds the viewer opted into — a setting that existed in the
    /// UI and was read by nothing until now.
    ///
    /// `skip(_:)` records the segment in `dismissedSkipSegments`, which is also what stops the
    /// button re-appearing, so a segment can only be auto-skipped once. Seeking backwards over an
    /// opening you have already passed therefore does not jump you forward again.
    private func autoSkipIfEnabled() {
        guard let segment = activeSkipSegment,
              settings.skipIntro.autoSkips(segment.kind)
        else { return }
        skip(segment)
    }

    /// The harness stages cards over a stream that deliberately never starts, and the loading
    /// cover is drawn over everything until the first frame — so it would sit on top of the one
    /// thing being looked at. False in any shipping build.
    private var stagesHarnessOverlays: Bool {
        #if DEBUG
        return PlayerHarness.skipSegments() != nil || PlayerHarness.stagesUpNext
        #else
        return false
        #endif
    }


    @ViewBuilder
    private var playerStatusOverlay: some View {
        // `showRecoveryOverlay`: the next source is being looked for, so the cover stays up even
        // though the failed engine has stopped loading.
        if isLoading || isRecoveringSource, !hasStartedPlayback, settings.player.loadingOverlayEnabled,
           !stagesHarnessOverlays {
            PlayerLoadingOverlay(request: request, showsDetail: settings.player.showPlayerLoadingStatus)
                .transition(.opacity)
        } else if showsPauseOverlay {
            PlayerPauseOverlay(
                request: request,
                showsClock: settings.player.osdClockEnabled,
                metadata: pauseMetadata,
                onDismiss: dismissPauseOverlay
            )
            .transition(.opacity)
        }

        if showsParentalGuide {
            ParentalGuideOverlay(warnings: parentalWarnings)
                .transition(.opacity)
        }

        partyOverlay

        // The party's own clock.
        //
        // The loop used to be driven by the engine's position observer alone, and that observer
        // goes quiet the moment playback pauses — so a pause made *here* was never noticed and
        // never published, while a pause made elsewhere arrived as a push and worked. Hence a
        // party in which the other device could pause you but you could not pause it. Upstream's
        // loop is a timer for exactly this reason; its 250ms is the same cadence `MPVEngine`
        // publishes `time-pos` at, which is why the observer looked sufficient.
        //
        // Attached here, to a view with no size, rather than to `PlayerView`'s body: that body
        // is at the type-checker's limit and this keeps a modifier off it.
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .task(id: party.isActive) { await runPartyTicker() }
    }

    private func runPartyTicker() async {
        guard party.isActive else {
            partyLoop.reset()
            return
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, party.isActive else { return }
            syncWithPartyIfNeeded(position: playbackPosition, duration: playbackDuration)
        }
    }

    /// One line of party news, and the standing note when this device has chosen to watch on its
    /// own.
    ///
    /// Said over the picture rather than in the panel: the moment a viewer needs to be told
    /// *"only the host can control playback"* is the moment they pressed pause and nothing
    /// happened, and they are not looking at a panel then.
    @ViewBuilder
    private var partyOverlay: some View {
        if let message = partyMessage ?? behindLine {
            VStack {
                Text(message)
                    .nuvioText(NuvioTextStyles.button)
                    .foregroundStyle(.white)
                    .padding(.horizontal, NuvioTheme.spacing.xl)
                    .padding(.vertical, NuvioTheme.spacing.md)
                    .background(Capsule().fill(.black.opacity(0.62)))
                    .padding(.top, NuvioTheme.layout.tvSafeVertical)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// How far behind the party this device deliberately is.
    private var behindLine: String? {
        guard partyLoop.isBehind, let behindMs = partyLoop.behindMs else { return nil }
        let seconds = Int(PartySync.reportedGapMs(behindMs) / 1000)
        let gap = seconds >= 60
            ? "\(seconds / 60) min"
            : "\(seconds) s"
        return L10n.format("party.behind_by", fallback: "%@ behind the party", gap)
    }

    private func observePlaybackState(paused: Bool, loading: Bool) {
        let wasPaused = isPaused
        isPaused = paused
        isLoading = loading
        if startLedger.reportStartsPlayback(loading: loading, session: engineSessionKey) {
            if !hasStartedPlayback { rememberLinkForReuse() }
            hasStartedPlayback = true
            showParentalGuideIfReady()
        }
        if !paused, !loading {
            emitAddonPlayerEvent(.start)
        } else if paused, !wasPaused, !isRouteChangePause {
            emitAddonPlayerEvent(.pause)
        }
        if paused != wasPaused {
            // Published from here rather than left to the loop's mismatch delay: that delay is
            // there to absorb a disagreement that arrives from elsewhere, and a viewer pressing
            // pause is not a disagreement — it is the command the party is waiting for.
            publishLocalPauseToParty()
            // A sustained pause lets the television sleep again; a buffer stall does not last
            // long enough to. See `PlaybackWakeLockPolicy`.
            PlaybackWakeLock.setPaused(paused)
            schedulePauseOverlay(paused: paused)
            if paused, !isRouteChangePause {
                simklPause()
                mdbListPause()
            } else if !paused {
                simklScrobble(position: playbackPosition, duration: playbackDuration)
                mdbListScrobble(position: playbackPosition, duration: playbackDuration)
            }
        }
        if paused, !wasPaused, isRouteChangePause { resumeAfterRouteChange() }
    }

    /// AirPods connecting or disconnecting deactivates the audio session, and the engine stops
    /// with it. On an Apple TV that is never the viewer asking to stop — the sound has simply
    /// moved back to the television — so playback is taken up again.
    ///
    /// The window is what keeps this off a deliberate pause: a route change stops playback
    /// within a frame or two of the notification, and nothing else does. A pause that arrives
    /// later than this is the viewer's, and is left alone.
    private var isRouteChangePause: Bool {
        guard let routeChangedAt else { return false }
        return Date().timeIntervalSince(routeChangedAt) < 2
    }

    private func resumeAfterRouteChange() {
        routeChangedAt = nil
        // Not while something is deliberately holding playback stopped and waiting on an answer.
        guard !showsStillWatchingPrompt, nextEpisodeCountdown == nil else { return }
        requestedPause = PlaybackTransportRequest(paused: false)
    }

    /// What the pause card's rule sees. `paused` is passed in rather than read back, because the
    /// state this schedules from is the transition being reported, not the one already stored.
    private func pauseCardState(paused: Bool) -> PlayerPauseCardPolicy.State {
        PlayerPauseCardPolicy.State(
            isPaused: paused,
            isEnabled: settings.player.pauseOverlayEnabled,
            hasStartedPlayback: hasStartedPlayback,
            panelOpen: engineChrome.panelOpen || showsSourcePanel || showsPartyPanel,
            promptOpen: nextEpisodeCountdown != nil || showsStillWatchingPrompt
        )
    }

    private func schedulePauseOverlay(paused: Bool) {
        pauseOverlayTask?.cancel()
        pauseOverlayTask = nil
        guard PlayerPauseCardPolicy.shouldRaise(pauseCardState(paused: paused)) else {
            withAnimation(NuvioMotion.quickTween) { showsPauseOverlay = false }
            return
        }
        pauseOverlayTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(PlayerPauseCardPolicy.delay))
            // Asked again on the way out: five seconds is long enough for the viewer to have
            // opened a panel, and the card must not arrive on top of it.
            guard !Task.isCancelled,
                  PlayerPauseCardPolicy.shouldRaise(pauseCardState(paused: isPaused))
            else { return }
            withAnimation(NuvioMotion.quickTween) { showsPauseOverlay = true }
        }
    }

    private func dismissPauseOverlay() {
        pauseOverlayTask?.cancel()
        pauseOverlayTask = nil
        withAnimation(NuvioMotion.quickTween) { showsPauseOverlay = false }
    }

    private func loadParentalGuide() async {
        guard settings.player.parentalGuideEnabled, let imdbId = request.imdbId else { return }
        parentalWarnings = await ParentalGuideClient.shared.warnings(imdbId: imdbId)
        showParentalGuideIfReady()
    }

    /// Loads title metadata and cast for the pause screen (upstream's `PauseOverlay`).
    /// Hits `StremioClient`'s cache when playback started from Details, and enriches cast photos
    /// from TMDB when credits enrichment is enabled.
    private func loadPauseMetadata() async {
        guard settings.player.pauseOverlayEnabled else { return }
        var meta: Meta?
        let candidates = addons.addonsProviding(
            resource: "meta", type: request.contentType, id: request.contentId
        )
        for addon in candidates {
            if let fetched = try? await StremioClient.shared.fetchMeta(
                addon: addon, type: request.contentType, id: request.contentId
            ) {
                meta = fetched
                break
            }
        }

        var logo = request.logo?.nilIfBlank ?? meta?.logo?.nilIfBlank
        let year = meta?.releaseInfo?.nilIfBlank ?? request.preview?.year.map(String.init)
        let episodeOverview = meta?.videos.first(where: { $0.id == request.videoId })?.overview?.nilIfBlank
        var description = episodeOverview ?? meta?.description?.nilIfBlank ?? request.preview?.description?.nilIfBlank
        var cast = meta?.castMembers ?? []

        if settings.tmdb.isUsable,
           let imdbId = request.imdbId?.nilIfBlank ?? meta?.imdbId?.nilIfBlank ?? (request.contentId.hasPrefix("tt") ? request.contentId : nil) {
            let enrichment = await TMDBClient.shared.enrich(
                imdbId: imdbId,
                type: ContentType.from(request.contentType),
                apiKey: settings.tmdb.apiKey,
                language: settings.tmdb.language,
                options: settings.tmdbOptions
            )
            if let enrichment {
                if settings.tmdb.useArtwork { logo = logo ?? enrichment.logo?.nilIfBlank }
                if settings.tmdb.useBasicInfo { description = description ?? enrichment.overview?.nilIfBlank }
                if settings.tmdb.useCredits, !enrichment.cast.isEmpty { cast = enrichment.cast }
            }
        }

        pauseMetadata = PlayerPauseMetadata(
            logo: logo,
            year: year,
            description: description,
            cast: cast
        )
    }

    /// Upstream's `tryShowParentalGuide` (1.2.0-beta.5, 5cd847de): once, and only after playback
    /// has started — not while the cover is still up because the warnings arrived first, and not
    /// again when a source fallback starts another engine session.
    private func showParentalGuideIfReady() {
        guard hasStartedPlayback, !isLoading, !hasShownParentalGuide, !parentalWarnings.isEmpty else { return }
        hasShownParentalGuide = true
        showsParentalGuide = true
        parentalGuideTask?.cancel()
        parentalGuideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            showsParentalGuide = false
        }
    }

    /// The fine-grained player clock also drives the skip button. Persisting progress on this
    /// cadence would be wasteful, but using only the five-second persistence tick makes a short
    /// recap interval impossible to catch.
    private func observePlaybackTime(_ position: Double, _ duration: Double) {
        placePercentResume(position: position, duration: duration)
        // A jump, back or forward, is a seek: the addons hear the current state again once it
        // settles, upstream's `scheduleProgressSyncAfterSeek`.
        if let last = lastObservedPosition, last > 0, position < last - 1 || position > last + 3 {
            scheduleAddonSeekResend()
        }
        lastObservedPosition = position
        playbackPosition = position
        if duration.isFinite, duration > 0 {
            let durationWasUnknown = playbackDuration == 0
            playbackDuration = duration
            loadSkipSegmentsIfNeeded(duration: duration)
            // The last chapter ends at the duration, so chapters that arrived first are read now.
            if durationWasUnknown, !lastChapters.isEmpty { adoptChapterSkipSegments(lastChapters) }
        }
        autoSkipIfEnabled()
        syncWithPartyIfNeeded(position: position, duration: duration)
    }

    // MARK: Watch party

    /// What this player is showing, in the terms a party keys everything on.
    private var partyMediaKey: String {
        PartyMedia.key(
            type: request.contentType,
            id: request.contentId,
            season: request.season,
            episode: request.episode
        )
    }

    /// One turn of the party loop, driven by the engine's position observer — which publishes at
    /// 4 Hz, the cadence upstream's own loop runs at.
    ///
    /// Cheap to call: without a party the loop resets and returns nothing, and that is the state
    /// nearly every playback is in.
    private func syncWithPartyIfNeeded(position: Double, duration: Double) {
        guard party.isActive else { return }
        var input = partyInput
        input.positionMs = Int64(position * 1000)
        if duration.isFinite { input.durationMs = Int64(duration * 1000) }
        let instructions = partyLoop.tick(input, store: party)
        for instruction in instructions { perform(instruction) }
        sharePartyStreamIfNeeded()
    }

    /// Announces a pause or a resume made on this device, at once.
    private func publishLocalPauseToParty() {
        guard party.isActive else { return }
        for instruction in partyLoop.localPlaybackToggled(partyInput, store: party) {
            perform(instruction)
        }
    }

    /// This device's state, in the terms the loop reads it.
    private var partyInput: PlayerPartyLoop.Input {
        PlayerPartyLoop.Input(
            positionMs: Int64(playbackPosition * 1000),
            durationMs: playbackDuration.isFinite ? Int64(playbackDuration * 1000) : 0,
            isPaused: isPaused,
            isLoading: isLoading,
            hasRendered: hasStartedPlayback,
            mediaKey: partyMediaKey,
            viewerRate: viewerPlaybackRate
        )
    }

    private func perform(_ instruction: PlayerPartyLoop.Instruction) {
        switch instruction {
        case .seek(let target):
            // Wrapped, so the position we were just told to adopt is not published straight back
            // as a command of our own.
            party.applyingCorrection { requestedSeek = Double(target) / 1000 }
        case .setRate(let rate):
            partyRate = rate
        case .restoreRate:
            partyRate = nil
        case .applyPause(let paused):
            party.applyingCorrection {
                requestedPause = PlaybackTransportRequest(paused: paused)
            }
        case .publish(let positionMs, let paused, let rate):
            Task {
                await party.publish(
                    positionMs: positionMs, paused: paused, rate: rate, mediaKey: partyMediaKey
                )
            }
        case .report(let status, let behindMs):
            party.report(status: status, mediaKey: partyMediaKey, behindMs: behindMs)
        case .message(let message):
            partyMessage = message.text
            partyMessageToken &+= 1
            let token = partyMessageToken
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                if partyMessageToken == token { partyMessage = nil }
            }
        }
    }

    /// Offers this device's resolved link to the party, when the host has sharing on.
    private func sharePartyStreamIfNeeded() {
        guard let active = party.party, active.isHost, active.isSharing,
              party.sharedStream?.url != request.streamURL
        else { return }
        Task { await party.share(stream: partyStream) }
    }

    /// Opens a link somebody else shared.
    ///
    /// Only when it is a different file: the sharer gets their own broadcast back through the
    /// heartbeat's snapshot, and reopening the stream already playing would restart the film for
    /// the person who started the party.
    private func adoptSharedStream(_ stream: PartyStream) {
        guard stream.url != request.streamURL, stream.mediaKey == partyMediaKey else { return }
        router.play(
            PlaybackRequest(
                streamURL: stream.url,
                title: request.title,
                subtitleLine: request.subtitleLine,
                streamName: stream.name ?? stream.addonName,
                filename: stream.filename,
                headers: stream.headers,
                contentId: request.contentId,
                contentType: request.contentType,
                videoId: request.videoId,
                season: request.season,
                episode: request.episode,
                poster: request.poster,
                backdrop: request.backdrop,
                logo: request.logo,
                startFromBeginning: false,
                preview: request.preview,
                nextUp: request.nextUp,
                imdbId: request.imdbId,
                subtitles: request.subtitles,
                sourceRequest: request.sourceRequest,
                sourceAddonName: stream.addonName,
                sourceAddonLogo: stream.addonLogo,
                sourceDescription: stream.description,
                sourceBingeGroup: stream.bingeGroup,
                clearKeys: stream.clearKeys
            )
        )
    }

    /// What this player is showing, in the terms a party describes a title.
    private var partyMedia: PartyMedia {
        PartyMedia(
            type: request.contentType,
            metaId: request.contentId,
            metaType: request.contentType,
            videoId: request.videoId,
            season: request.season,
            episode: request.episode,
            title: request.title,
            episodeTitle: request.subtitleLine,
            poster: request.poster,
            background: request.backdrop,
            logo: request.logo,
            // What this device is playing, described rather than linked, so the others can find
            // the same release in their own source lists. Without it a member has nothing to
            // match against and the party agrees on the title but not on the file.
            source: PartySource(
                filename: request.filename,
                bingeGroup: request.sourceBingeGroup,
                addonId: request.sourceAddonName,
                name: request.streamName
            )
        )
    }

    /// The link this device resolved, offered to the party so everybody opens the same file.
    private var partyStream: PartyStream {
        PartyStream(
            mediaKey: partyMediaKey,
            url: request.streamURL,
            headers: request.headers,
            name: request.streamName,
            addonName: request.sourceAddonName ?? "",
            addonLogo: request.sourceAddonLogo,
            filename: request.filename,
            clearKeys: request.clearKeys
        )
    }

    /// Chapters arrive from the engine whenever its list changes, and are empty again when the
    /// engine is replaced by a fallback — which is what clears segments derived from a file the
    /// new engine may not be playing the same way.
    private func adoptChapterSkipSegments(_ chapters: [PlayerChapter]) {
        lastChapters = chapters
        let derived = settings.player.skipIntroEnabled
            ? ChapterSkipSegments.segments(from: chapters, duration: playbackDuration)
            : []
        guard derived != chapterSkipSegments else { return }
        chapterSkipSegments = derived
        remergeSkipSegments()
    }

    private func remergeSkipSegments() {
        skipSegments = ChapterSkipSegments.merge(
            api: apiSkipSegments, chapters: chapterSkipSegments, isMovie: request.episode == nil
        )
    }

    private func loadSkipSegmentsIfNeeded(duration: Double) {
        guard settings.player.skipIntroEnabled, duration > 0, skipLookupKey == nil else { return }
        guard request.episode != nil else {
            loadMovieSkipSegmentsIfNeeded()
            return
        }

        let ids = [request.videoId, request.contentId, request.imdbId ?? ""]
        let directAnime = ids.lazy.compactMap(Self.animeEpisode(from:)).first
        let key: String
        if let directAnime {
            key = "\(directAnime.source):\(directAnime.id):\(directAnime.episode)"
        } else if let imdbId = ids.lazy.first(where: { $0.hasPrefix("tt") }),
                  let episode = request.episode {
            key = "imdb:\(imdbId.split(separator: ":")[0]):\(episode)"
        } else {
            return
        }
        skipLookupKey = key

        let introDbUrl = settings.skipIntro.introDbApiUrl
        let animeSkipClientId = settings.skipIntro.animeSkipEnabled
            ? settings.skipIntro.animeSkipClientId
            : ""
        let simklClientId = settings.tracking.simklClientId
        let imdbId = ids.lazy.first(where: { $0.hasPrefix("tt") })
            .map { String($0.split(separator: ":")[0]) }
        let season = request.season
        let episode = request.episode

        Task {
            let merged: [SkipSegment]
            if let directAnime {
                merged = await Self.animeIdSkipSegments(
                    directAnime, imdbId: imdbId, season: season, episode: episode,
                    duration: duration, introDbUrl: introDbUrl,
                    animeSkipClientId: animeSkipClientId, simklClientId: simklClientId
                )
            } else {
                merged = await Self.imdbSkipSegments(
                    imdbId: imdbId, season: season, episode: episode, duration: duration,
                    introDbUrl: introDbUrl, animeSkipClientId: animeSkipClientId,
                    simklClientId: simklClientId
                )
            }
            guard skipLookupKey == key else { return }
            apiSkipSegments = merged
            remergeSkipSegments()
        }
    }

    /// The IMDb path. All providers at once, then merged category by category: asking them in
    /// turn and taking the first non-empty answer loses segments whenever a provider is partly
    /// populated, which is normal.
    private static func imdbSkipSegments(
        imdbId: String?, season: Int?, episode: Int?, duration: Double,
        introDbUrl: String, animeSkipClientId: String, simklClientId: String
    ) async -> [SkipSegment] {
        async let introDb: [SkipSegment] = {
            guard let imdbId, let season, let episode else { return [] }
            // An empty setting means "use the public endpoint", not "skip this provider".
            return await SkipIntroClient.shared.introDbSegments(
                baseURL: introDbUrl, imdbId: imdbId, season: season, episode: episode
            )
        }()

        async let anime: (aniSkip: [SkipSegment], animeSkip: [SkipSegment]) = {
            guard let imdbId, let episode else { return ([], []) }

            // Simkl first. ARM indexes a flat per-season array of MAL ids, which is wrong
            // whenever anime numbering and TVDB numbering disagree — and it gets the episode
            // number wrong the same way, so a second cour asks AniSkip about episode 1 when
            // the anime calls it 13. Simkl answers both. See `SimklIdResolution`.
            let simkl = await SkipIntroClient.shared.simklResolution(
                imdbId: imdbId, season: season ?? 1, episode: episode, clientId: simklClientId
            )
            let animeEpisode = simkl?.animeEpisode ?? episode
            var aniSkip: [SkipSegment] = []
            if let malId = simkl?.malId {
                aniSkip = await SkipIntroClient.shared.segments(
                    malId: malId, episode: animeEpisode, episodeLength: duration
                )
            }
            // Anime-Skip needs only the AniList id (upstream's cb06272b), so Simkl's is used
            // directly; ARM is asked only for what Simkl did not answer.
            var animeSkip: [SkipSegment] = []
            if let anilistId = simkl?.anilistId, !animeSkipClientId.isEmpty {
                animeSkip = await SkipIntroClient.shared.animeSkipSegments(
                    anilistId: anilistId, episode: animeEpisode, season: nil,
                    episodeLength: duration, clientId: animeSkipClientId
                )
            }
            guard aniSkip.isEmpty || animeSkip.isEmpty else { return (aniSkip, animeSkip) }

            // Kept as the fallback rather than removed, as upstream did: the Simkl client id
            // is the viewer's here rather than shipped, and no marks at all is worse.
            let entries = await SkipIntroClient.shared.armEntries(imdbId: imdbId)
            guard !entries.isEmpty else { return (aniSkip, animeSkip) }

            if aniSkip.isEmpty, let malId = SkipIntroClient.malId(
                fromSeasonEntries: entries.map(\.myanimelist), season: season ?? 1
            ) {
                aniSkip = await SkipIntroClient.shared.segments(
                    malId: malId, episode: episode, episodeLength: duration
                )
            }
            if animeSkip.isEmpty {
                animeSkip = await Self.animeSkipSegments(
                    entries: entries, season: season, episode: episode,
                    episodeLength: duration, clientId: animeSkipClientId
                )
            }
            return (aniSkip, animeSkip)
        }()

        let (aniSkip, animeSkip) = await anime
        return SkipIntroClient.merge(SkipIntroClient.byPriority(
            introDb: await introDb, aniSkip: aniSkip, animeSkip: animeSkip
        ))
    }

    /// The `mal:` / `kitsu:` path, as upstream's `getSkipIntervalsForMal` / `ForKitsu`. Simkl
    /// trades the id for the others: MAL for AniSkip (a Kitsu id has none of its own), AniList
    /// for Anime-Skip, and IMDb plus TVDB numbering for IntroDB. Without a Simkl client id only a
    /// `mal:` id gets anything — AniSkip, directly.
    private static func animeIdSkipSegments(
        _ anime: AnimeEpisodeId, imdbId: String?, season: Int?, episode: Int?,
        duration: Double, introDbUrl: String, animeSkipClientId: String, simklClientId: String
    ) async -> [SkipSegment] {
        let resolved = await SkipIntroClient.shared.simklAnimeIds(
            source: anime.source, id: anime.id, episode: anime.episode, clientId: simklClientId
        )

        async let aniSkip: [SkipSegment] = {
            let malId = anime.source == "mal" ? Int(anime.id) : resolved?.malId
            guard let malId else { return [] }
            return await SkipIntroClient.shared.segments(
                malId: malId, episode: anime.episode, episodeLength: duration
            )
        }()

        async let animeSkip: [SkipSegment] = {
            guard let anilistId = resolved?.anilistId, !animeSkipClientId.isEmpty else { return [] }
            return await SkipIntroClient.shared.animeSkipSegments(
                anilistId: anilistId, episode: anime.episode, season: nil,
                episodeLength: duration, clientId: animeSkipClientId
            )
        }()

        async let introDb: [SkipSegment] = {
            guard let imdb = imdbId ?? resolved?.imdbId else { return [] }
            // The request's own numbering when it carries one, else Simkl's TVDB mapping.
            let introSeason = season ?? resolved?.tvdb?.season
            guard let introSeason else { return [] }
            let introEpisode = (season != nil ? episode : nil)
                ?? resolved?.tvdb?.episode ?? anime.episode
            return await SkipIntroClient.shared.introDbSegments(
                baseURL: introDbUrl, imdbId: imdb, season: introSeason, episode: introEpisode
            )
        }()

        return SkipIntroClient.merge(SkipIntroClient.byPriority(
            introDb: await introDb, aniSkip: await aniSkip, animeSkip: await animeSkip
        ))
    }

    /// A film's marks come from IntroDB alone: the anime providers are keyed by episode and
    /// have nothing to say about one. Only the credits and any scene after them are on offer,
    /// which is also what the post-play card reads to decide when the film is actually over.
    private func loadMovieSkipSegmentsIfNeeded() {
        let ids = [request.videoId, request.contentId, request.imdbId ?? ""]
        guard let imdbId = ids.lazy.first(where: { $0.hasPrefix("tt") })
            .map({ String($0.split(separator: ":")[0]) })
        else { return }

        let key = "movie:\(imdbId)"
        skipLookupKey = key
        let introDbUrl = settings.skipIntro.introDbApiUrl

        Task {
            let segments = await SkipIntroClient.shared.introDbMovieSegments(
                baseURL: introDbUrl, imdbId: imdbId
            )
            guard skipLookupKey == key else { return }
            apiSkipSegments = segments
            remergeSkipSegments()
        }
    }

    /// Anime-Skip is keyed by AniList id, per season. Upstream tries the season's own id first
    /// with no season filter, then falls back to the first season's id *with* one — a show whose
    /// seasons are separate AniList entries and one whose seasons live under a single entry are
    /// both common, and the two attempts cover each case.
    private static func animeSkipSegments(
        entries: [SkipIntroClient.ArmEntry],
        season: Int?,
        episode: Int,
        episodeLength: Double,
        clientId: String
    ) async -> [SkipSegment] {
        guard !clientId.isEmpty else { return [] }
        let anilistIds = entries.map(\.anilist)
        let seasonSpecific = SkipIntroClient.anilistId(
            fromSeasonEntries: anilistIds, season: season ?? 1
        )
        let first = anilistIds.compactMap { $0 }.first

        if let seasonSpecific {
            let found = await SkipIntroClient.shared.animeSkipSegments(
                anilistId: seasonSpecific, episode: episode, season: nil,
                episodeLength: episodeLength, clientId: clientId
            )
            if !found.isEmpty { return found }
        }
        guard let first, first != seasonSpecific else { return [] }
        return await SkipIntroClient.shared.animeSkipSegments(
            anilistId: first, episode: episode, season: season,
            episodeLength: episodeLength, clientId: clientId
        )
    }

    private func skip(_ segment: SkipSegment) {
        guard let target = PostCreditsScene.skipTarget(
            for: segment, in: skipSegments, durationSeconds: playbackDuration
        ) else { return }
        dismissedSkipSegments.insert(segment.id)
        requestedSeek = target
    }

    /// Android's in-player Episodes panel opens the stream picker for the selected episode.
    /// Keeping the same transition on tvOS means the current player is dismissed before the
    /// next source is resolved, avoiding two full-screen playback covers fighting for focus.
    private func chooseEpisode(_ episode: StreamRequest) {
        router.playback = nil
        router.openStreams(episode)
    }

    struct AnimeEpisodeId: Equatable {
        var source: String
        var id: String
        var episode: Int
    }

    /// `mal:<id>:<episode>` and `kitsu:<id>:<episode>`, as the anime addons write them.
    /// Upstream routes both (`getSkipIntervalsForMal` / `ForKitsu`); this read only `mal:`, so a
    /// Kitsu episode had no skip marks at all.
    nonisolated static func animeEpisode(from id: String) -> AnimeEpisodeId? {
        let parts = id.split(separator: ":")
        guard parts.count >= 3 else { return nil }
        let source = parts[0].lowercased()
        guard source == "mal" || source == "kitsu",
              !parts[1].isEmpty, let episode = Int(parts[2])
        else { return nil }
        return AnimeEpisodeId(source: source, id: String(parts[1]), episode: episode)
    }

    // MARK: Trakt

    private var traktCredentials: (clientId: String, token: String)? {
        let tracking = settings.tracking
        guard tracking.traktScrobbleEnabled, tracking.isTraktAuthenticated,
              !tracking.traktClientId.isEmpty else { return nil }
        return (tracking.traktClientId, tracking.traktAccessToken)
    }

    private func reportMediaServerProgress(position: Double, isPaused: Bool) {
        guard let target = request.serverTarget, let sourceId = request.serverMediaSourceId else { return }
        let now = Date()
        let eventType: ServerPlaybackEventType
        if !didReportMediaServerStart {
            didReportMediaServerStart = true
            lastMediaServerReport = now
            eventType = .start
        } else if now.timeIntervalSince(lastMediaServerReport) >= 15 {
            lastMediaServerReport = now
            eventType = .progress
        } else {
            return
        }
        let session = ServerPlaybackSession(
            target: target,
            mediaSourceId: sourceId,
            url: request.streamURL,
            headers: request.headers,
            subtitles: [],
            playSessionId: request.serverPlaySessionId,
            playMethod: .directPlay,
            durationMs: request.serverDurationMs
        )
        let posMs = Int64(max(0, position) * 1000)
        Task {
            await mediaServers.reportPlayback(
                session,
                event: ServerPlaybackEvent(type: eventType, positionMs: posMs, isPaused: isPaused)
            )
        }
    }

    private func scrobble(position: Double, duration: Double) {
        guard !didSendTrackingStop, !isLivePlayback, let credentials = traktCredentials,
              let imdbId = request.imdbId, duration > 0 else { return }
        let percent = min(max(position / duration * 100, 0), 100)
        // One `start`, then periodic updates only when the needle has actually moved.
        let action: TraktClient.ScrobbleAction = didScrobbleStart ? .pause : .start
        guard !didScrobbleStart || percent - lastScrobbleProgress >= 5 else { return }
        didScrobbleStart = true
        lastScrobbleProgress = percent

        Task {
            let numbers = await traktNumbers(imdbId: imdbId, credentials: credentials)
            await TraktClient.shared.scrobble(
                action: action, imdbId: imdbId, type: ContentType.from(request.contentType),
                season: numbers.season, episode: numbers.episode,
                progressPercent: percent,
                clientId: credentials.clientId, token: credentials.token
            )
        }
    }

    /// The addon's episode in Trakt's numbering. See `EpisodeNumbering`.
    private func traktNumbers(
        imdbId: String, credentials: (clientId: String, token: String)
    ) async -> (season: Int?, episode: Int?) {
        guard ContentType.from(request.contentType) == .series,
              let season = request.season, let episode = request.episode
        else { return (request.season, request.episode) }
        let numbers = await EpisodeNumbering.shared.traktNumbers(
            season: season, episode: episode, videoId: request.videoId,
            imdbId: imdbId, source: numberingSource,
            clientId: credentials.clientId, token: credentials.token
        )
        return (numbers.season, numbers.episode)
    }

    private var numberingSource: EpisodeNumbering.Source {
        EpisodeNumbering.Source(contentId: request.contentId, library: library, addons: addons)
    }

    /// - Parameter trackersOnly: the background stop below, which reports the finish to the
    ///   tracking accounts and leaves the addon's playback open, as upstream's does.
    private func scrobbleStop(progressPercent explicitPercent: Double? = nil, trackersOnly: Bool = false) {
        if !trackersOnly {
            emitAddonPlayerEvent(.stop)
            addonPlayerEnded = true
        }
        guard !didSendTrackingStop else { return }
        let percent = explicitPercent ?? {
            guard playbackDuration > 0 else { return 0 }
            return min(100, max(0, playbackPosition / playbackDuration * 100))
        }()
        guard didScrobbleStart || simklSessionActive || mdbListSessionActive || percent >= 80
        else { return }
        didSendTrackingStop = true
        if let target = request.serverTarget, let sourceId = request.serverMediaSourceId {
            let session = ServerPlaybackSession(
                target: target,
                mediaSourceId: sourceId,
                url: request.streamURL,
                headers: request.headers,
                subtitles: [],
                playSessionId: request.serverPlaySessionId,
                playMethod: .directPlay,
                durationMs: request.serverDurationMs
            )
            let posMs = Int64(max(0, playbackPosition) * 1000)
            Task {
                await mediaServers.reportPlayback(
                    session,
                    event: ServerPlaybackEvent(type: .stop, positionMs: posMs, isPaused: true)
                )
            }
        }
        if let credentials = traktCredentials, let imdbId = request.imdbId {
            Task {
                let numbers = await traktNumbers(imdbId: imdbId, credentials: credentials)
                await TraktClient.shared.scrobble(
                    action: .stop, imdbId: imdbId, type: ContentType.from(request.contentType),
                    season: numbers.season, episode: numbers.episode,
                    progressPercent: percent,
                    clientId: credentials.clientId, token: credentials.token
                )
            }
        }
        if let credentials = simklCredentials {
            simklStop(percent: percent, credentials: credentials)
        }
        // A playback that began past the bar with no session is the end of a viewing the account
        // already has: no stop, or it would book a second watch (`simklPlaybackHadSession`).
        if mdbListScrobbleAllowed, mdbListHadPlaybackSession
            || (mdbListStartPercent.map { $0 < Double(mdbListMinProgress) } ?? false) {
            Task { await sendMDBListScrobble(.stop, percent: percent) }
        }
        simklSessionActive = false
        mdbListSessionActive = false
    }

    /// Upstream's `emitBackgroundStopScrobble` (1.2.0-beta.9, 9706bbc2): leaving the app with a
    /// playback at or past the completion bar reports the stop then. Otherwise a film paused in
    /// its credits was only ever a pause, and never a watch, whenever the system ended the app
    /// before the player closed. Below the bar nothing goes out; the stop stays for the close.
    private func backgroundCompletionStop() {
        guard playbackDuration > 0 else { return }
        let percent = min(100, max(0, playbackPosition / playbackDuration * 100))
        guard percent >= 80 else { return }
        scrobbleStop(progressPercent: percent, trackersOnly: true)
    }

    // MARK: Tracking addons

    /// Upstream's `emitAddonPlayerEvent` (1.2.0-beta.5, 868e6a4f0): the episode's own id, else the
    /// title's, with the position and duration in milliseconds. A debrid placeholder clip is
    /// reported to nobody.
    private func emitAddonPlayerEvent(_ action: AddonPlayerAction, resend: Bool = false) {
        guard !addonPlayerEnded, !request.isTrailer else { return }
        let duration = playbackDuration.isFinite ? max(playbackDuration, 0) : 0
        let durationMs = Int64(duration * 1000)
        guard !AddonEvents.isShortPlaceholder(durationMs: durationMs) else { return }
        let target = (request.videoId.nilIfBlank ?? request.contentId.nilIfBlank).map {
            AddonPlayerEventTarget(type: request.contentType, videoId: $0)
        }
        let positionMs = Int64(max(playbackPosition.isFinite ? playbackPosition : 0, 0) * 1000)
        for event in addonPlayerEvents.emit(action, target: target, resend: resend) {
            AddonEventDispatcher.shared.player(
                event.target, action: event.action,
                currentTimeMs: positionMs, durationMs: durationMs, addons: addons.enabledAddons
            )
        }
    }

    /// `seekProgressSyncDebounceMs`: 700 ms after the last jump.
    private func scheduleAddonSeekResend() {
        addonSeekResend?.cancel()
        addonSeekResend = Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let action = addonPlayerEvents.lastAction else { return }
            emitAddonPlayerEvent(action, resend: true)
        }
    }

    // MARK: Simkl

    private var simklCredentials: (clientId: String, token: String)? {
        let tracking = settings.tracking
        guard tracking.simklScrobbleEnabled, tracking.isSimklAuthenticated,
              !tracking.simklClientId.isEmpty else { return nil }
        return (tracking.simklClientId, tracking.simklAccessToken)
    }

    /// Where Simkl counts this playback as watched, sent on every call as `min_progress`: the
    /// viewer's threshold, or the credits marker when IntroDB has one.
    private var simklMinProgress: Int {
        Int(SimklCompletion.thresholdPercent(
            userThreshold: settings.tracking.simklWatchedThresholdPercent,
            contentEnd: SimklCompletion.contentEndPercent(segments: apiSkipSegments, duration: playbackDuration)
        ))
    }

    private func simklScrobble(position: Double, duration: Double) {
        guard !didSendTrackingStop, !simklSessionActive, !isLivePlayback, duration > 0,
              let credentials = simklCredentials,
              !(request.imdbId ?? request.contentId).isEmpty else { return }
        let percent = min(100, max(0, position / duration * 100))
        if simklStartPercent == nil { simklStartPercent = percent }
        // Matches Android: resuming something already beyond Simkl's completion threshold must
        // not create another history entry.
        guard percent < 80 else { return }
        simklSessionActive = true
        simklHadPlaybackSession = true
        Task {
            await SimklClient.shared.scrobble(
                action: .start,
                imdbId: request.imdbId, contentId: request.contentId,
                type: ContentType.from(request.contentType),
                season: request.season, episode: request.episode,
                progressPercent: percent,
                minProgress: simklMinProgress,
                clientId: credentials.clientId, token: credentials.token
            )
        }
    }

    /// Upstream's `SimklTrackingScrobbler` stop (1.2.0-beta.4): the stop asks Simkl for a rewatch
    /// where the rules allow — Automatic on every finished playback with a session, Ask where a run
    /// is open or the viewer said yes before it — and the answer corrects the plan and the runs.
    private func simklStop(percent: Double, credentials: (clientId: String, token: String)) {
        let tracking = settings.tracking
        let minProgress = simklMinProgress
        let threshold = Double(minProgress)
        let seriesKey = SimklRewatchConsent.seriesKey(contentType: request.contentType, contentId: request.contentId)
        let media = SimklClient.trackingMedia(imdbId: request.imdbId, contentId: request.contentId, title: request.title)
        let runningSession = SimklRewatchRuns.activeSessionId(for: media, in: simklAccount.snapshot.rewatchSessions)
        // A session the account runs releases the yes: it was for the run that session is.
        if runningSession != nil { rewatchConsent.releaseGrant(seriesKey) }
        let allowRewatch = SimklRewatchPolicy.shouldRecordOnStop(
            mode: tracking.simklRewatchMode,
            accountType: tracking.simklAccountType,
            isStop: true,
            progress: percent,
            completionThreshold: threshold,
            hasRunningSession: runningSession != nil,
            consented: rewatchConsent.isGranted(seriesKey),
            hasPlaybackSession: SimklRewatchPolicy.playbackHadSession(
                hasPlaybackSession: simklHadPlaybackSession, startProgress: simklStartPercent, completionThreshold: threshold
            )
        )
        let isMovie = request.contentType == "movie"
        Task {
            let result = await SimklClient.shared.scrobble(
                action: .stop,
                imdbId: request.imdbId, contentId: request.contentId,
                type: ContentType.from(request.contentType),
                season: request.season, episode: request.episode,
                progressPercent: percent,
                minProgress: minProgress,
                allowRewatch: allowRewatch,
                clientId: credentials.clientId, token: credentials.token
            )
            // The account named a plan that cannot hold sessions: every rewatch decision is gated
            // on it, so the stored plan is corrected where the answer is.
            if result?.rewatchStatus == .proRequired { tracking.simklAccountType = SimklRewatchPolicy.freePlan }
            // A dismissal was for this playback, which has ended.
            rewatchConsent.clearDismissal(seriesKey)
            guard result?.rewatchId != nil else { return }
            // A movie's session is never read, so this is the only release its yes gets. A show
            // keeps it until its session is seen, or autoplay's next episode would ask again.
            if isMovie { rewatchConsent.releaseGrant(seriesKey) }
            await simklAccount.refresh(tracking: tracking, force: true)
        }
    }

    private func simklPause() {
        guard simklSessionActive, playbackDuration > 0, let credentials = simklCredentials,
              !(request.imdbId ?? request.contentId).isEmpty else { return }
        simklSessionActive = false
        let percent = min(100, max(0, playbackPosition / playbackDuration * 100))
        Task {
            await SimklClient.shared.scrobble(
                action: .pause,
                imdbId: request.imdbId, contentId: request.contentId,
                type: ContentType.from(request.contentType),
                season: request.season, episode: request.episode,
                progressPercent: percent,
                minProgress: simklMinProgress,
                clientId: credentials.clientId, token: credentials.token
            )
        }
    }

    // MARK: MDBList

    /// MDBList's scrobble follows Simkl's shape rather than Trakt's: one `start` per session, a
    /// `pause` when playback stops, and a `stop` at the end.
    ///
    /// The token is fetched rather than read — MDBList's expire, and a scrobble against a dead one
    /// reports nothing while reporting success. See `MDBListSession`.
    private var mdbListScrobbleAllowed: Bool {
        let tracking = settings.tracking
        return tracking.mdbListScrobbleEnabled && tracking.isMDBListAuthenticated
            && !request.contentId.isEmpty
    }

    private func mdbListScrobble(position: Double, duration: Double) {
        guard !didSendTrackingStop, !mdbListSessionActive, !isLivePlayback, duration > 0,
              mdbListScrobbleAllowed
        else { return }
        let percent = min(100, max(0, position / duration * 100))
        if mdbListStartPercent == nil { mdbListStartPercent = percent }
        // As with Simkl: resuming something already past the completion threshold must not write
        // a second history entry for it.
        guard percent < Double(mdbListMinProgress) else { return }
        mdbListSessionActive = true
        mdbListHadPlaybackSession = true
        Task { await sendMDBListScrobble(.start, percent: percent) }
    }

    /// `min_progress` for MDBList: the viewer's MDBList threshold, or the credits marker.
    private var mdbListMinProgress: Int {
        Int(SimklCompletion.thresholdPercent(
            userThreshold: settings.tracking.mdbListWatchedThresholdPercent,
            contentEnd: SimklCompletion.contentEndPercent(segments: apiSkipSegments, duration: playbackDuration)
        ))
    }

    private func mdbListPause() {
        guard mdbListSessionActive, playbackDuration > 0, mdbListScrobbleAllowed else { return }
        mdbListSessionActive = false
        let percent = min(100, max(0, playbackPosition / playbackDuration * 100))
        Task { await sendMDBListScrobble(.pause, percent: percent) }
    }

    private func sendMDBListScrobble(
        _ action: MDBListClient.ScrobbleAction, percent: Double
    ) async {
        guard let token = await MDBListSession.token(settings.tracking) else { return }
        // MDBList numbers episodes as TMDB does. See `EpisodeNumbering`.
        var season = request.season, episode = request.episode
        if ContentType.from(request.contentType) == .series, let s = season, let e = episode {
            let numbers = await EpisodeNumbering.shared.mdbListNumbers(
                season: s, episode: e, videoId: request.videoId,
                source: numberingSource, imdbId: request.imdbId, tmdbApiKey: settings.tmdb.apiKey
            )
            season = numbers.season
            episode = numbers.episode
        }
        await MDBListClient.shared.scrobble(
            action,
            contentId: request.contentId,
            contentType: ContentType.from(request.contentType),
            imdbId: request.imdbId,
            season: season,
            episode: episode,
            progressPercent: percent,
            minProgress: mdbListMinProgress,
            token: token
        )
    }

    // MARK: Next episode

    /// Honours the percent / minutes-before-end threshold from Playback settings.
    /// The film case of post-play. Series are left to `advanceIfDue` and the next-episode card;
    /// two overlays due at the same instant is how one gets drawn over the other.
    private func offerRecommendationsIfDue(position: Double, duration: Double) {
        guard settings.player.postPlayRecommendationsEnabled,
              ContentType.from(request.contentType) == .movie,
              !dismissedRecommendations, duration > 0
        else { return }

        let threshold = settings.player.postPlayMovieThresholdPercent
        let progress = position / duration
        // IntroDB's credits mark, when this film has one, is a far better answer than the
        // percentage — see `triggerPositionSeconds`. It arrives asynchronously, so both the
        // prefetch and the card re-read it on every tick rather than caching a position.
        let tailWindow = PostPlayRecommendation.tailWindowSeconds(
            mode: settings.player.nextEpisodeThresholdMode,
            percent: settings.player.nextEpisodeThresholdPercent,
            minutesBeforeEnd: settings.player.nextEpisodeThresholdMinutesBeforeEnd,
            durationSeconds: duration
        )

        if !fetchedRecommendations,
           progress >= PostPlayRecommendation.prefetchProgress(
            thresholdPercent: threshold,
            durationSeconds: duration,
            segments: skipSegments,
            tailWindowSeconds: tailWindow
           ) {
            fetchedRecommendations = true
            Task { await loadRecommendations() }
        }

        guard !movieRecommendations.isEmpty,
              PostPlayRecommendation.shouldShow(
                contentType: .movie,
                positionSeconds: position,
                durationSeconds: duration,
                thresholdPercent: threshold,
                segments: skipSegments,
                tailWindowSeconds: tailWindow
              )
        else { return }
        showsRecommendations = true
    }

    private func loadRecommendations() async {
        // The detail screen's own view model, run headless. Reusing it rather than
        // reimplementing the fetch is the point: "more like this" has three sources and a
        // fallback chain, and a second copy of that would drift from the first.
        let model = MetaDetailsViewModel()
        await model.load(
            request: DetailRequest(itemId: request.contentId, itemType: request.contentType),
            addonStore: addons,
            settings: settings
        )
        movieRecommendations = PostPlayRecommendation.cards(
            from: model.moreLikeThis, excluding: request.contentId
        )
    }

    /// Warms the next episode's source list while this one is still playing.
    ///
    /// Pressing the next-episode card re-asked every installed addon from nothing, so the list a
    /// viewer had been looking at thirty seconds earlier was rebuilt while they waited. The
    /// answers are cached in `StremioClient`; this only decides when to go and get them.
    ///
    /// Ahead of the countdown: by the time the card is on screen the viewer is already pressing
    /// it, and a prefetch that finishes after the press has bought nothing. `shouldPrefetchNextEpisode`
    /// owns *when* — it asks the card's own threshold one lead early, which a flat lead could not,
    /// because that threshold is a viewer setting and can put the card minutes from the end.
    private func prefetchNextEpisodeIfDue(position: Double, duration: Double) {
        guard settings.player.preloadNextEpisodeSources,
              !didPrefetchNextEpisode,
              let next = request.nextUp,
              settings.player.shouldPrefetchNextEpisode(position: position, duration: duration, segments: skipSegments)
        else { return }
        didPrefetchNextEpisode = true

        let providers = addons.enabledAddons.filter {
            $0.supports(resource: "stream", type: next.contentType)
        }
        let candidates = next.streamIdCandidates
        let targets = providers.compactMap { addon -> (Addon, String)? in
            guard let id = candidates.first(where: {
                addon.handles(id: $0, resource: "stream", type: next.contentType)
            }) else { return nil }
            return (addon, id)
        }
        guard !targets.isEmpty else { return }

        Task.detached(priority: .utility) {
            // Grouped by the id each addon declared, because two addons can want different
            // namespaces for the same episode — the same rule the real load applies.
            for (addon, videoId) in targets {
                await StremioClient.shared.prefetchStreams(
                    addons: [addon], type: next.contentType, videoId: videoId
                )
            }
        }
    }

    private func advanceIfDue(position: Double, duration: Double) {
        guard settings.player.autoPlayNextEpisodeEnabled, request.nextUp != nil,
              !didDeclineNextEpisode, nextEpisodeCountdown == nil, !showsStillWatchingPrompt,
              settings.player.shouldAdvanceToNextEpisode(position: position, duration: duration, segments: skipSegments)
        else { return }
        if settings.player.stillWatchingEnabled,
           consecutiveAutoAdvances >= settings.player.stillWatchingEpisodeThreshold,
           !handledStillWatchingPrompt {
            handledStillWatchingPrompt = true
            showsStillWatchingPrompt = true
            requestedPause = PlaybackTransportRequest(paused: true)
            return
        }
        beginPostPlayCountdown()
    }

    @ViewBuilder
    private var stillWatchingOverlay: some View {
        if showsStillWatchingPrompt {
            StillWatchingOverlay(
                continuePlayback: continueAfterStillWatchingPrompt,
                stopAutoPlay: stopAutoPlayAfterStillWatchingPrompt
            )
            .padding(.trailing, NuvioTheme.layout.tvSafeHorizontal)
            .padding(.bottom, dp(110))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottomTrailing)))
        }
    }

    private func continueAfterStillWatchingPrompt() {
        showsStillWatchingPrompt = false
        PlaybackSessionStore.shared.resetAutoAdvanceCount()
        consecutiveAutoAdvances = 0
        beginPostPlayCountdown()
    }

    private func stopAutoPlayAfterStillWatchingPrompt() {
        showsStillWatchingPrompt = false
        didDeclineNextEpisode = true
        PlaybackSessionStore.shared.resetAutoAdvanceCount()
    }

    @ViewBuilder
    private var movieRecommendationsOverlay: some View {
        if showsRecommendations && !movieRecommendations.isEmpty {
            MovieRecommendationsOverlay(
                title: request.title,
                cards: movieRecommendations,
                onPlay: { card in
                    // Opens the title rather than starting it: a recommendation has no chosen
                    // stream, and picking one is the stream list's job, not a card's.
                    dismissedRecommendations = true
                    showsRecommendations = false
                    dismiss()
                    router.openDetail(card)
                },
                onDismiss: {
                    dismissedRecommendations = true
                    showsRecommendations = false
                }
            )
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var postPlayOverlay: some View {
        if let countdown = nextEpisodeCountdown, let next = request.nextUp {
            PostPlayOverlay(
                next: next,
                countdown: countdown,
                continuePlayback: continueToNextEpisode,
                cancel: declineNextEpisode
            )
            .padding(.trailing, NuvioTheme.layout.tvSafeHorizontal)
            .padding(.bottom, dp(110))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottomTrailing)))
        }
    }

    private func beginPostPlayCountdown() {
        guard postPlayTask == nil else { return }
        nextEpisodeCountdown = 8
        postPlayTask = Task { @MainActor in
            for remaining in stride(from: 8, through: 1, by: -1) {
                nextEpisodeCountdown = remaining
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
            }
            continueToNextEpisode()
        }
    }

    /// Menu's first claim once the panels are closed, matching Android's chain: a prompt over
    /// the picture is dismissed before the transport is, and long before playback ends.
    private func dismissTransientPrompt() {
        if showsPauseOverlay {
            dismissPauseOverlay()
        } else if nextEpisodeCountdown != nil {
            declineNextEpisode()
        } else if showsStillWatchingPrompt {
            stopAutoPlayAfterStillWatchingPrompt()
        }
    }

    /// The transport's next-episode button: no countdown, no consent prompt — the viewer has
    /// already decided by pressing it.
    /// What is playing, in the terms the next episode's source list can look for: the addon's own
    /// `bingeGroup` when it published one, and the filename either way. Most addons publish no
    /// `bingeGroup` at all, which is why the second half exists — see `NextEpisodeSourceMatch`.
    private var playingRelease: NextEpisodeSourceMatch.Release {
        NextEpisodeSourceMatch.Release(
            bingeGroup: request.sourceBingeGroup,
            filename: request.filename?.nilIfBlank
                ?? NextEpisodeSourceMatch.filenameFromURL(request.streamURL),
            season: request.season,
            episode: request.episode,
            addonName: request.sourceAddonName?.nilIfBlank
        )
    }

    private func playNextEpisodeNow() {
        postPlayTask?.cancel()
        postPlayTask = nil
        nextEpisodeCountdown = nil
        didDeclineNextEpisode = false
        scrobbleStop()
        guard let next = request.nextUp else { return }
        PlaybackSessionStore.shared.markAutoAdvance(
            to: next.videoId,
            // Only offered when the viewer asked for it; the stream screen decides what to do
            // with it, and ignores it entirely when the preference is off.
            release: settings.player.preferBingeGroupNextEpisode ? playingRelease : nil
        )
        router.openStreams(next)
        dismiss()
    }

    private func continueToNextEpisode() {
        postPlayTask?.cancel()
        postPlayTask = nil
        nextEpisodeCountdown = nil
        scrobbleStop()
        advanceToNextEpisode()
        dismiss()
    }

    private func declineNextEpisode() {
        postPlayTask?.cancel()
        postPlayTask = nil
        nextEpisodeCountdown = nil
        didDeclineNextEpisode = true
    }

    private func advanceToNextEpisode() {
        guard settings.player.autoPlayNextEpisodeEnabled, !didDeclineNextEpisode,
              let next = request.nextUp else { return }
        PlaybackSessionStore.shared.markAutoAdvance(
            to: next.videoId,
            // Only offered when the viewer asked for it; the stream screen decides what to do
            // with it, and ignores it entirely when the preference is off.
            release: settings.player.preferBingeGroupNextEpisode ? playingRelease : nil
        )
        router.openStreams(next)
    }

    /// Recorded once playback has actually started, as upstream does, so a link that never
    /// played is not offered again. Live channels have no "same place" to come back to.
    private func rememberLinkForReuse() {
        guard settings.player.reuseLastLinkEnabled, !isLivePlayback,
              let name = request.streamName?.nilIfBlank ?? request.sourceAddonName?.nilIfBlank
        else { return }
        LastStreamLinkStore.save(
            LastStreamLink(
                url: request.streamURL,
                streamName: name,
                filename: request.filename,
                headers: request.headers,
                addonName: request.sourceAddonName,
                addonLogo: request.sourceAddonLogo,
                description: request.sourceDescription,
                bingeGroup: request.sourceBingeGroup,
                clearKeys: request.clearKeys,
                sourceStableKey: request.sourceStableKey,
                cachedAt: Date()
            ),
            contentType: request.contentType,
            videoId: request.videoId
        )
    }

    private var resumePosition: Double {
        if let resumeAt = request.resumeAt, resumeAt > 0 { return resumeAt }
        guard let progress = resumableProgress, progress.percentOnly != true else { return 0 }
        return progress.positionSeconds
    }

    /// The share of the stream to start at, for a percent-only row; nil for a real position.
    private var resumeFraction: Double? {
        if let resumeAt = request.resumeAt, resumeAt > 0 { return nil }
        guard let progress = resumableProgress, progress.percentOnly == true,
              progress.fraction > 0, progress.fraction < 1 else { return nil }
        return progress.fraction
    }

    private var resumableProgress: WatchProgress? {
        guard !request.startFromBeginning,
              let progress = library.progress(forVideoId: request.videoId),
              !progress.isFinished(threshold: settings.watchedThreshold)
        else { return nil }
        return progress
    }

    /// Upstream's `tryApplyPendingResumeProgress` for a percent-only row: once the stream knows
    /// its duration, seek to the fraction — unless the engine started there itself, as mpv does.
    private func placePercentResume(position: Double, duration: Double) {
        if !didSeedPercentResume {
            didSeedPercentResume = true
            if recoveryResumePosition == nil, let fraction = resumeFraction { percentResume = (fraction, nil) }
        }
        guard let pending = percentResume, duration.isFinite, duration > 0 else { return }
        if let target = pending.target {
            if position + 5 >= target { percentResume = nil }
            return
        }
        let target = pending.fraction * duration
        if position + 5 >= target {
            percentResume = nil
        } else {
            percentResume = (pending.fraction, target)
            requestedSeek = target
        }
    }

    /// Live: by the engine's own account, or by the catalogue type. Either way there is no
    /// position to come back to — see `PlayerLivePolicy`.
    private var isLivePlayback: Bool {
        engineChrome.isLive || PlayerLivePolicy.isLiveContentType(request.contentType)
    }

    private func persist(position: Double, duration: Double, completed: Bool) {
        guard duration > 0 || completed, !isLivePlayback else { return }
        guard completed || percentResume == nil else { return }
        guard !request.isTrailer else { return }
        if completed {
            guard let existing = library.progress(forVideoId: request.videoId) else { return }
            library.markWatched(
                contentId: request.contentId,
                contentType: request.contentType,
                videoId: request.videoId,
                season: request.season,
                episode: request.episode,
                duration: existing.durationSeconds
            )
            return
        }
        // Watching it again spends the dismissal. Otherwise one wave-away silences the series
        // for good, including seasons that have not aired yet.
        let remaining = NextUpDismissal.clearing(
            contentId: request.contentId, from: settings.layout.dismissedNextUpKeys
        )
        if remaining.count != settings.layout.dismissedNextUpKeys.count {
            settings.layout.dismissedNextUpKeys = remaining
        }
        library.record(
            contentId: request.contentId,
            contentType: request.contentType,
            videoId: request.videoId,
            season: request.season,
            episode: request.episode,
            position: position,
            duration: duration,
            preview: request.preview
        )
    }
}

// MARK: - AVPlayerViewController bridge

private struct AVPlayerContainer: UIViewControllerRepresentable {
    let request: PlaybackRequest
    let resumeAt: Double
    /// Applied to tracks the container itself carries; addon tracks are drawn by the overlay.
    let subtitleStyle: SubtitleStyle
    let subtitleTracks: [Subtitle]
    /// How the addon-track menu is grouped — `subtitle_organization_mode`. The engine that
    /// groups them has existed since the port began; nothing was telling it which mode to use,
    /// so every viewer got "by language" whatever they had chosen.
    let subtitleOrganization: SubtitleOrganizationMode
    let selectedSubtitle: Subtitle?
    let onSelectSubtitle: (Subtitle?) -> Void
    let seekTarget: Double?
    let onSeekApplied: () -> Void
    let pauseRequest: PlaybackTransportRequest?
    let onPauseApplied: () -> Void
    let onChooseSource: (() -> Void)?
    /// Mirrors the MPV transport's engine button so the switch works in both directions.
    let onSwitchEngine: (() -> Void)?
    let frameRateMatchingMode: FrameRateMatchingMode
    let audioLanguages: [String]
    let onPlaybackState: (Bool, Bool) -> Void
    let onTick: (Double, Double) -> Void
    let onProgress: (Double, Double, Bool) -> Void
    /// Called when AVFoundation cannot open the source, with its own account of why, so the
    /// caller can hand the stream to MPV or — when the viewer chose this engine deliberately —
    /// say what happened instead of leaving a black screen.
    let onFailed: (String?) -> Void
    /// Whether the transport bar is on screen.  AVKit owns it and never volunteers the fact, so
    /// the layers the host draws on top — the skip card above all — had no way to tell bare
    /// picture from a control row the viewer was in the middle of using.
    let onChromeChange: (PlayerChromeState) -> Void
    let onFinished: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onProgress: onProgress, onFinished: onFinished, onTick: onTick, onFailed: onFailed,
            onPlaybackState: onPlaybackState, onChromeChange: onChromeChange
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.delegate = context.coordinator
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = false
        // The system player will match the panel to the asset, but only when asked — the
        // property defaults to off.  AVKit restores the previous mode itself when full-screen
        // playback ends, so `start` and `startStop` behave alike on this engine.
        controller.appliesPreferredDisplayCriteriaAutomatically = frameRateMatchingMode != .off

        guard let url = Self.playbackURL(request.streamURL) else {
            // AVFoundation needs a parsed `URL`; MPV takes the string as it stands, which is
            // why a link the addon has not escaped plays on one engine and shows a black
            // screen with no message on the other.
            Task { @MainActor in onFailed(L10n.text("player.error_unplayable_url")) }
            return controller
        }

        // Addons hand back `behaviorHints.proxyHeaders.request` for sources that need auth
        // or a specific referer; AVURLAsset can only take those at construction time.
        let resolvedHeaders = PlaybackUserAgentFallback.resolvePlaybackHeaders(
            for: request.streamURL, headers: request.headers
        )
        let options: [String: Any] = resolvedHeaders.isEmpty
            ? [:]
            : ["AVURLAssetHTTPHeaderFieldsKey": resolvedHeaders]
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        item.externalMetadata = metadata()
        loadArtwork(into: item)
        item.textStyleRules = subtitleStyle.textStyleRules

        let player = AVPlayer(playerItem: item)
        player.automaticallyWaitsToMinimizeStalling = true
        // The same preference the MPV engine gets through `alang`/`slang`. AVFoundation takes it
        // as selection criteria and applies it to every item, including the next episode.
        if !audioLanguages.isEmpty {
            player.setMediaSelectionCriteria(
                AVPlayerMediaSelectionCriteria(preferredLanguages: audioLanguages, preferredMediaCharacteristics: nil),
                forMediaCharacteristic: .audible
            )
        }
        controller.player = player

        context.coordinator.appliedSubtitleStyle = subtitleStyle
        context.coordinator.attach(player: player, item: item, resumeAt: resumeAt)
        PlaybackAudioSession.activateMoviePlayback()
        player.play()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if context.coordinator.appliedSubtitleStyle != subtitleStyle {
            controller.player?.currentItem?.textStyleRules = subtitleStyle.textStyleRules
            context.coordinator.appliedSubtitleStyle = subtitleStyle
        }

        let menuSignature = subtitleTracks.map(\.id).joined(separator: "|")
            + "#\(selectedSubtitle?.id ?? "off")#\(onChooseSource != nil)#\(onSwitchEngine != nil)"
        if context.coordinator.appliedMenuSignature != menuSignature {
            var menuItems: [UIMenuElement] = []
            if !subtitleTracks.isEmpty { menuItems.append(subtitleMenu()) }
            if let onChooseSource {
                menuItems.append(UIAction(
                    title: L10n.text("player.sources"), image: UIImage(systemName: "list.bullet")
                ) { _ in onChooseSource() })
            }
            if let onSwitchEngine {
                menuItems.append(UIAction(
                    title: L10n.text("player.switch_engine"),
                    image: UIImage(systemName: "arrow.triangle.2.circlepath")
                ) { _ in onSwitchEngine() })
            }
            controller.transportBarCustomMenuItems = menuItems
            context.coordinator.appliedMenuSignature = menuSignature
        }
        if let seekTarget, context.coordinator.applySeek(seekTarget) {
            onSeekApplied()
        }
        if let pauseRequest, context.coordinator.applyPause(pauseRequest) {
            onPauseApplied()
        }
    }

    /// tvOS has no API to add a track to the system subtitle picker, so addon tracks get their
    /// own transport-bar menu next to it.
    private func subtitleMenu() -> UIMenu {
        let off = UIAction(title: "Off", state: selectedSubtitle == nil ? .on : .off) { _ in
            onSelectSubtitle(nil)
        }

        let groups = SubtitleSelector.group(subtitleTracks, mode: subtitleOrganization)
        let children: [UIMenuElement] = groups.map { group in
            let actions = group.items.map { subtitle in
                UIAction(
                    title: subtitle.label ?? subtitle.addonName ?? subtitle.displayLanguage,
                    state: subtitle.id == selectedSubtitle?.id ? .on : .off
                ) { _ in
                    onSelectSubtitle(subtitle)
                }
            }
            return UIMenu(title: group.title, options: .displayInline, children: actions)
        }

        return UIMenu(
            title: L10n.text("player.addon_subtitles", fallback: "Addon Subtitles"),
            image: UIImage(systemName: "captions.bubble"),
            children: [off] + children
        )
    }

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.detach()
        controller.player?.pause()
        controller.player = nil
    }

    /// Addons hand back links they have not always escaped — a space or a bracket in a
    /// filename is enough — and `URL(string:)` refuses those outright. Escaping what is left
    /// after the first attempt recovers the common case without touching links that were
    /// already valid.
    static func playbackURL(_ string: String) -> URL? {
        if let url = URL(string: string) { return url }
        return string
            .addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
            .flatMap(URL.init(string:))
    }

    /// Artwork used to be fetched with `Data(contentsOf:)` while the view was being built: a
    /// synchronous download on the main thread, holding the whole interface — and the start of
    /// playback — for as long as the poster host took to answer.
    private func loadArtwork(into item: AVPlayerItem) {
        guard let artworkURL = (request.poster ?? request.backdrop).flatMap(URL.init(string:))
        else { return }
        // Awaited from the main actor rather than handed to a detached task: the request
        // suspends instead of blocking, and the player item is only ever touched here.
        Task { @MainActor in
            guard let (data, _) = try? await URLSession.shared.data(from: artworkURL),
                  !data.isEmpty else { return }
            let artwork = AVMutableMetadataItem()
            artwork.identifier = .commonIdentifierArtwork
            artwork.value = data as NSData
            artwork.dataType = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
                ? kCMMetadataBaseDataType_PNG as String
                : kCMMetadataBaseDataType_JPEG as String
            item.externalMetadata += [artwork]
        }
    }

    /// Drives the tvOS Info panel and Now Playing screen.
    private func metadata() -> [AVMetadataItem] {
        var items: [AVMetadataItem] = []

        func add(_ identifier: AVMetadataIdentifier, _ value: String?) {
            guard let value = value?.nilIfBlank else { return }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            items.append(item)
        }

        add(.commonIdentifierTitle, request.title)
        add(.iTunesMetadataTrackSubTitle, request.subtitleLine)
        add(.commonIdentifierDescription, request.streamName)

        return items
    }

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        private let onProgress: (Double, Double, Bool) -> Void
        private let onFinished: () -> Void
        private let onTick: (Double, Double) -> Void
        private let onFailed: (String?) -> Void
        private let onPlaybackState: (Bool, Bool) -> Void
        private let onChromeChange: (PlayerChromeState) -> Void
        private var statusObserver: NSKeyValueObservation?
        private var timeObserver: Any?
        private var cueObserver: Any?
        private weak var player: AVPlayer?
        private var endObserver: NSObjectProtocol?
        private var failureObserver: NSObjectProtocol?
        private var timeControlObserver: NSKeyValueObservation?
        private var lastPauseRequest: PlaybackTransportRequest?
        var appliedSubtitleStyle: SubtitleStyle?
        var appliedMenuSignature: String?

        init(
            onProgress: @escaping (Double, Double, Bool) -> Void,
            onFinished: @escaping () -> Void,
            onTick: @escaping (Double, Double) -> Void,
            onFailed: @escaping (String?) -> Void,
            onPlaybackState: @escaping (Bool, Bool) -> Void,
            onChromeChange: @escaping (PlayerChromeState) -> Void
        ) {
            self.onProgress = onProgress
            self.onFinished = onFinished
            self.onTick = onTick
            self.onFailed = onFailed
            self.onPlaybackState = onPlaybackState
            self.onChromeChange = onChromeChange
            super.init()
        }

        /// The one hook AVKit gives onto its transport bar.  It fires as the transition starts,
        /// which is what the layers above want: the skip card should step out of the way of a
        /// control row that is on its way in, not a frame after it has arrived.
        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willTransitionToVisibilityOfTransportBar isVisible: Bool,
            with coordinator: AVPlayerViewControllerAnimationCoordinator
        ) {
            onChromeChange(PlayerChromeState(controlsVisible: isVisible, panelOpen: false))
        }

        func attach(player: AVPlayer, item: AVPlayerItem, resumeAt: Double) {
            self.player = player

            // A container AVFoundation has no demuxer for fails here rather than at
            // construction, so this is the only place the refusal can be caught.
            statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
                guard item.status == .failed else { return }
                let reason = (item.error as NSError?)?.localizedDescription
                Task { @MainActor in self?.onFailed(reason) }
            }

            // A container that opens and then stops part-way through never reaches `.failed`;
            // this is the only notice of it, and without it the picture simply freezes.
            failureObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] note in
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                self?.onFailed(error?.localizedDescription)
            }
            timeControlObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
                let state: (paused: Bool, loading: Bool)
                switch player.timeControlStatus {
                case .playing: state = (false, false)
                case .waitingToPlayAtSpecifiedRate: state = (false, true)
                case .paused: state = (true, false)
                @unknown default: state = (false, false)
                }
                Task { @MainActor in self?.onPlaybackState(state.paused, state.loading) }
            }

            if resumeAt > 1 {
                let target = CMTime(seconds: resumeAt, preferredTimescale: 600)
                player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            }

            // Persist every 5s — often enough to survive a hard power-off, rare enough
            // to keep disk writes off the playback path.
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 5, preferredTimescale: 1),
                queue: .main
            ) { [weak self] time in
                guard let self, let duration = player.currentItem?.duration.seconds,
                      duration.isFinite, duration > 0 else { return }
                self.onProgress(time.seconds, duration, false)
            }

            // Cue changes need a much finer clock than the persistence tick — a quarter second
            // keeps subtitles in sync without the cost of a per-frame observer.
            cueObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
                queue: .main
            ) { [weak self] time in
                let duration = self?.player?.currentItem?.duration.seconds ?? 0
                self?.onTick(time.seconds, duration)
            }

            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self] _ in
                self?.onFinished()
            }
        }

        /// Returns false for the duplicate SwiftUI update emitted while the seek is in flight.
        func applySeek(_ seconds: Double) -> Bool {
            guard seconds.isFinite, seconds >= 0 else { return false }
            player?.seek(
                to: CMTime(seconds: seconds, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            )
            return player != nil
        }

        func applyPause(_ request: PlaybackTransportRequest) -> Bool {
            guard lastPauseRequest != request else { return false }
            lastPauseRequest = request
            if request.paused { player?.pause() } else { player?.play() }
            return player != nil
        }

        func detach() {
            if let player {
                if let timeObserver { player.removeTimeObserver(timeObserver) }
                if let cueObserver { player.removeTimeObserver(cueObserver) }
            }
            timeObserver = nil
            cueObserver = nil
            statusObserver?.invalidate()
            statusObserver = nil
            timeControlObserver?.invalidate()
            timeControlObserver = nil
            if let endObserver {
                NotificationCenter.default.removeObserver(endObserver)
            }
            endObserver = nil
            if let failureObserver {
                NotificationCenter.default.removeObserver(failureObserver)
            }
            failureObserver = nil
        }

        deinit { detach() }
    }
}
