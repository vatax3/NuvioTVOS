import Foundation
import Observation

/// Port of `PlayerSettingsDataStore` — the playback surface, which is by far the largest
/// settings category in NuvioTV. Key strings match the Android preference names exactly.
@Observable
@MainActor
final class PlayerSettingsStore: PreferenceStore {
    init(defaults: UserDefaults = .standard) {
        super.init(namespace: "player", defaults: defaults)
        migrateAutoPlaySource()
        migrateStyledSubtitleOverride()
    }

    /// `subtitle_style_override` (ours: keep, scale, force) gave way to upstream's separate ASS/SSA
    /// style in 1.0.69. What the viewer chose is carried over: scaling copies the text size, and
    /// forcing copies the whole text style with "Customize ASS/SSA" on. Left at its default, a
    /// styled track keeps its own look, as upstream's does — the old default's size never reached
    /// one anyway, since mpv's `scale` mode reads `sub-scale` and the size was a font size.
    private func migrateStyledSubtitleOverride() {
        guard let raw = storedValue("subtitle_style_override") as? String else { return }
        migrating {
            switch raw {
            case "SCALE":
                assSubtitleSize = subtitleSize
            case "FORCE":
                subtitleCustomizeAss = true
                assSubtitleSize = subtitleSize
                assSubtitleVerticalOffset = subtitleVerticalOffset
                assSubtitleBold = subtitleBold
                assSubtitleTextColor = subtitleTextColor
                assSubtitleBackgroundColor = subtitleBackgroundColor
                assSubtitleOutlineEnabled = subtitleOutlineEnabled
                assSubtitleOutlineColor = subtitleOutlineColor
                assSubtitleOutlineWidth = subtitleOutlineWidth
                assSubtitleFontId = subtitleFontId
                assSubtitleBackgroundRadius = subtitleBackgroundRadius
                assSubtitleShadowEnabled = subtitleShadowEnabled
                assSubtitleShadowOpacity = subtitleShadowOpacity
                assSubtitleShadowSize = subtitleShadowSize
            default:
                break
            }
            remove("subtitle_style_override")
        }
    }

    /// The source setting's old values were this app's own. `ANY` is upstream's `ALL_SOURCES`;
    /// the two debrid narrowings move to a key of their own, so a viewer using one keeps it.
    private func migrateAutoPlaySource() {
        guard let raw = storedValue("stream_auto_play_source") as? String,
              StreamAutoPlaySource(rawValue: raw) == nil else { return }
        migrating {
            if let filter = StreamAutoPlayDebridFilter(rawValue: raw), filter != .off,
               storedValue("stream_auto_play_debrid_filter") == nil {
                setOption("stream_auto_play_debrid_filter", filter)
            }
            setOption("stream_auto_play_source", StreamAutoPlaySource.allSources)
        }
    }

    // MARK: - Engine

    var internalPlayerEngine: InternalPlayerEngine {
        get {
            option("internal_player_engine", default: PlayerEngineRouting.preferenceOrder.first {
                PlayerEngineRouting.Availability(
                    aether: AetherEngineSupport.isAvailable, mpv: MPVEngineSupport.isAvailable
                ).has($0)
            } ?? .exoplayer)
        }
        set { setOption("internal_player_engine", newValue) }
    }

    var playerPreference: PlayerPreference {
        get { option("player_preference", default: .internalPlayer) }
        set { setOption("player_preference", newValue) }
    }

    var mpvHardwareDecodeMode: MpvHardwareDecodeMode {
        get { option("mpv_hardware_decode_mode", default: .hardwareDirect) }
        set { setOption("mpv_hardware_decode_mode", newValue) }
    }

    /// Off by default, as upstream's is. It was on here from the first settings pass with no
    /// reason recorded, and upstream's source fallback (1.2.0-beta.1) is unavailable while it is on.
    var autoSwitchInternalPlayerOnError: Bool {
        get { bool("auto_switch_internal_player_on_error", default: false) }
        set { setBool("auto_switch_internal_player_on_error", newValue) }
    }

    // MARK: - Video output

    var resizeMode: ResizeMode {
        get { option("resize_mode", default: .fit) }
        set { setOption("resize_mode", newValue) }
    }

    /// Android stores the mode alongside the older boolean and derives one from the other, so a
    /// profile written by either version resolves to the same behaviour.  Kept identical here
    /// because these keys are synced between devices.
    ///
    /// **The default diverges from Android deliberately, and this is why.** On Apple TV the
    /// criteria we hand `AVDisplayManager` are the only way the system learns what is about to
    /// play — its frame rate *and* its dynamic range, which `AVDisplayCriteria` carries together
    /// and which tvOS then applies according to the viewer's own Match Content switches. Off
    /// meant we told it nothing: 23.976 fps film ran at whatever the panel was already doing, and
    /// no HDR mode was ever requested. Worse, on the AVPlayer path we passed that same `off`
    /// straight into `appliesPreferredDisplayCriteriaAutomatically`, which AVKit sets to `true`
    /// by itself — so the default actively switched off something Apple gives for free.
    ///
    /// Android's equivalent is off by default because it drives a different mechanism there.
    /// Copying the value rather than the intent is what made this a parity bug rather than parity.
    ///
    /// `.start` rather than `.startStop`: matching on the way in and leaving the panel there
    /// avoids a second mode change, and a second black frame, every time the viewer steps out.
    var frameRateMatchingMode: FrameRateMatchingMode {
        get {
            option(
                "frame_rate_matching_mode",
                default: bool("frame_rate_matching", default: true) ? .start : .off
            )
        }
        set {
            setOption("frame_rate_matching_mode", newValue)
            setBool("frame_rate_matching", newValue != .off)
        }
    }

    // MARK: - Dolby Vision / HDR

    // MARK: - Audio

    var preferredAudioLanguage: String {
        get { string("preferred_audio_language", default: "") }
        set { setString("preferred_audio_language", newValue) }
    }

    var secondaryPreferredAudioLanguage: String {
        get { string("secondary_preferred_audio_language", default: "") }
        set { setString("secondary_preferred_audio_language", newValue) }
    }

    /// Which libmpv audio driver to use. See `MpvAudioOutput` — the default is not cosmetic,
    /// it is the difference between sound and silence on Apple TV hardware.
    /// `hdr-compute-peak`. Default `auto`, which is mpv's own — see `HDRPeakDetection` for why
    /// forcing `yes` was the thing worth removing rather than a value worth guessing at.
    var hdrPeakDetection: HDRPeakDetection {
        get { option("mpv_hdr_peak_detection", default: .automatic) }
        set { setOption("mpv_hdr_peak_detection", newValue) }
    }

    /// `preload_next_episode_sources`. On by default: the cost is one round of addon requests
    /// near the end of an episode, and the thing it buys is the next one starting without a wait.
    var preloadNextEpisodeSources: Bool {
        get { bool("preload_next_episode_sources", default: true) }
        set { setBool("preload_next_episode_sources", newValue) }
    }

    var mpvAudioOutput: MpvAudioOutput {
        get { option("mpv_audio_output", default: .automatic) }
        set { setOption("mpv_audio_output", newValue) }
    }

    /// `auto` here is mpv's `auto-safe`: take multichannel only when the output has confirmed
    /// it, and downmix otherwise.
    var audioOutputChannels: AudioOutputChannels {
        get { option("audio_output_channels", default: .auto) }
        set { setOption("audio_output_channels", newValue) }
    }

    /// `post_play_recommendations_enabled`: what to offer when a film ends. On by default, as
    /// upstream has it — playback ending with nothing on screen is the behaviour being fixed.
    var postPlayRecommendationsEnabled: Bool {
        get { bool("post_play_recommendations_enabled", default: true) }
        set { setBool("post_play_recommendations_enabled", newValue) }
    }

    /// `post_play_movie_threshold_percent`: how far into a film the cards appear. Episodes keep
    /// following the next-episode threshold, which is a separate control.
    var postPlayMovieThresholdPercent: Int {
        get {
            PostPlayRecommendation.clampThreshold(
                int("post_play_movie_threshold_percent",
                    default: PostPlayRecommendation.defaultThresholdPercent)
            )
        }
        set { setInt("post_play_movie_threshold_percent", PostPlayRecommendation.clampThreshold(newValue)) }
    }

    /// `player_stats_hud_enabled`: puts a Stats button in the stream information panel, which
    /// toggles the live overlay. Two steps rather than one because the overlay is a diagnostic —
    /// it should be reachable during playback without being reachable by accident.
    var statsOverlayEnabled: Bool {
        get { bool("player_stats_hud_enabled", default: false) }
        set { setBool("player_stats_hud_enabled", newValue) }
    }

    /// Whether the in-player amplification survives the film it was set on.
    ///
    /// Off by default, as upstream has it, and the default is the right one: amplification is
    /// usually a fix for one badly mastered release, and carrying it into the next film is how
    /// somebody ends up wondering why everything is loud.
    var persistAudioAmplification: Bool {
        get { bool("persist_audio_amplification", default: false) }
        set { setBool("persist_audio_amplification", newValue) }
    }

    /// The amplification to start playback at. Only read when the switch above is on; written
    /// whenever the player's own control moves, so turning the switch on adopts what is set now.
    var audioAmplificationDb: Int {
        get { int("audio_amplification_db", default: 0) }
        set { setInt("audio_amplification_db", newValue) }
    }

    /// `remember_audio_delay_per_device`: stores the audio delay per audio output route
    /// (HDMI/eARC vs AirPods/Bluetooth) and restores it on playback start and route changes.
    /// Local to this device (`SettingsBlob.localOnlyPlayerKeys`), matching upstream.
    var rememberAudioDelayPerDevice: Bool {
        get { bool("remember_audio_delay_per_device", default: false) }
        set { setBool("remember_audio_delay_per_device", newValue) }
    }

    /// How loud the centre channel is folded into a downmix — the dialogue control.
    ///
    /// See `PlayerAudioMix.centerMixLevel(db:)`: zero means libswresample's own default, so the
    /// setting starts out changing nothing.
    var centerMixLevelDb: Int {
        get { int("center_mix_level_db", default: 0) }
        set { setInt("center_mix_level_db", newValue) }
    }

    /// `--audio-normalize-downmix`. Prevents a 5.1 track clipping when it is folded to stereo,
    /// at the cost of some level.
    var downmixNormalization: Bool {
        get { bool("downmix_normalization_enabled", default: false) }
        set { setBool("downmix_normalization_enabled", newValue) }
    }

    /// `downmix_lfe_level`: see `DownmixLfeLevel`. Local to the device, like the output layout.
    var downmixLfeLevel: DownmixLfeLevel {
        get { option("downmix_lfe_level", default: .off) }
        set { setOption("downmix_lfe_level", newValue) }
    }

    // MARK: - Subtitles

    /// Defaults to the television's own language, where Android defaults to nothing.
    ///
    /// Empty meant we never handed mpv an `slang` list at all, so track selection fell through to
    /// whatever the file listed first — a viewer with a French television reported landing on
    /// Finnish every time, one row above the French forced track the file even marked as default.
    /// An explicit "None" is still storable and still honoured: it writes `""`, which reads back
    /// as `""` rather than as absent.
    var subtitlePreferredLanguage: String {
        get { string("subtitle_preferred_language", default: "device") }
        set { setString("subtitle_preferred_language", newValue) }
    }

    var subtitleSecondaryLanguage: String {
        get { string("subtitle_secondary_language", default: "") }
        set { setString("subtitle_secondary_language", newValue) }
    }

    var subtitleShowOnlyPreferredLanguages: Bool {
        get { bool("subtitle_show_only_preferred_languages", default: false) }
        set { setBool("subtitle_show_only_preferred_languages", newValue) }
    }

    var subtitleUseForcedSubtitles: Bool {
        get { bool("subtitle_use_forced_subtitles", default: true) }
        set { setBool("subtitle_use_forced_subtitles", newValue) }
    }

    /// Off by default: an SDH track is still a correct subtitle track, and a viewer who chose
    /// one may have chosen it deliberately.
    var subtitleStripSDH: Bool {
        get { bool("subtitle_strip_sdh", default: false) }
        set { setBool("subtitle_strip_sdh", newValue) }
    }

    /// A scale, 0.5–3. The settings blob carries upstream's percentage under the same key; before
    /// it was converted (1.0.69), an Android app's 100 landed here as is, so anything above the
    /// range is read as that percentage.
    var subtitleSize: Double {
        get { Self.subtitleScale(double("subtitle_size", default: 1.0)) }
        set { setDouble("subtitle_size", newValue) }
    }

    /// A separate subtitle colour and brightness for HDR and Dolby Vision pictures.
    ///
    /// Off by default, and the reason it exists is the engine change in 1.0.52: with Dolby Vision
    /// now delivered natively instead of tone-mapped, pure white subtitles are rendered at the
    /// panel's PQ peak rather than at SDR white, which on a bright television is glare rather
    /// than text. The raw keys are upstream's, for the shared account import.
    var subtitleHDRStyleEnabled: Bool {
        get { bool("subtitle_hdr_style_enabled", default: false) }
        set { setBool("subtitle_hdr_style_enabled", newValue) }
    }

    var subtitleHDRTextColor: String {
        get { string("subtitle_hdr_text_color", default: "#FFFFFFFF") }
        set { setString("subtitle_hdr_text_color", newValue) }
    }

    /// 0–100, mapped onto 30%–100% of full brightness: even at zero the text stays readable.
    var subtitleHDRBrightness: Double {
        get { double("subtitle_hdr_brightness", default: SubtitleStyle.hdrBrightnessDefault) }
        set { setDouble("subtitle_hdr_brightness", newValue) }
    }

    /// Dim the player's own controls on HDR video too, by the same brightness curve.
    ///
    /// Off by default, and only meaningful with the HDR style on, as upstream has it: the
    /// transport's white text and fills are drawn at the panel's peak on an HDR picture just as a
    /// subtitle is, and a bar raised in a dark scene is the brightest thing in the room.
    var subtitleHDRDimPlayerControls: Bool {
        get { bool("subtitle_hdr_dim_player_controls", default: false) }
        set { setBool("subtitle_hdr_dim_player_controls", newValue) }
    }

    var subtitleBold: Bool {
        get { bool("subtitle_bold", default: false) }
        set { setBool("subtitle_bold", newValue) }
    }

    var subtitleTextColor: String {
        get { string("subtitle_text_color", default: "#FFFFFFFF") }
        set { setString("subtitle_text_color", newValue) }
    }

    var subtitleBackgroundColor: String {
        get { string("subtitle_background_color", default: "#00000000") }
        set { setString("subtitle_background_color", newValue) }
    }

    var subtitleOutlineEnabled: Bool {
        get { bool("subtitle_outline_enabled", default: true) }
        set { setBool("subtitle_outline_enabled", newValue) }
    }

    var subtitleOutlineColor: String {
        get { string("subtitle_outline_color", default: "#FF000000") }
        set { setString("subtitle_outline_color", newValue) }
    }

    /// `subtitle_outline_width`: a whole number from 1 to 5, clamped on read and write as
    /// upstream's is (1.2.0-beta.2). Ours took 0 to 6 in halves until 1.0.68; the key is an `Int`
    /// in the blob both apps write, so a half was never pushed and a 6 or 0 was out of their range.
    var subtitleOutlineWidth: Int {
        get {
            let stored = (storedValue("subtitle_outline_width") as? NSNumber)?.doubleValue
            return SubtitleStyle.clampedOutlineWidth(stored.map { Int($0.rounded()) } ?? SubtitleStyle.outlineWidthDefault)
        }
        set { setInt("subtitle_outline_width", SubtitleStyle.clampedOutlineWidth(newValue)) }
    }

    nonisolated static func subtitleScale(_ stored: Double) -> Double {
        let scale = stored > 3 ? stored / 100 : stored
        return min(3, max(0.5, scale))
    }

    var subtitleVerticalOffset: Double {
        get { double("subtitle_vertical_offset", default: 0) }
        set { setDouble("subtitle_vertical_offset", newValue) }
    }

    // Upstream 1.2.0-beta.1: font, background roundness and drop shadow, clamped on read as
    // theirs are, since a synced value may come from either app.

    /// `SubtitleFonts.default`, `.serif`, `.mono`, or an imported font's `custom-<uuid>`.
    var subtitleFontId: String {
        get { SubtitleFontStore.shared.currentId(string("subtitle_font_id", default: SubtitleFonts.defaultId)) }
        set { setString("subtitle_font_id", newValue) }
    }

    var subtitleBackgroundRadius: Int {
        get { min(SubtitleStyle.backgroundRadiusMax, max(0, int("subtitle_background_radius", default: 0))) }
        set { setInt("subtitle_background_radius", min(SubtitleStyle.backgroundRadiusMax, max(0, newValue))) }
    }

    var subtitleShadowEnabled: Bool {
        get { bool("subtitle_shadow_enabled", default: false) }
        set { setBool("subtitle_shadow_enabled", newValue) }
    }

    /// 0–100 %.
    var subtitleShadowOpacity: Int {
        get { min(100, max(0, int("subtitle_shadow_opacity", default: SubtitleStyle.shadowOpacityDefault))) }
        set { setInt("subtitle_shadow_opacity", min(100, max(0, newValue))) }
    }

    var subtitleShadowSize: Int {
        get {
            min(SubtitleStyle.shadowSizeRange.upperBound, max(SubtitleStyle.shadowSizeRange.lowerBound,
                int("subtitle_shadow_size", default: SubtitleStyle.shadowSizeDefault)))
        }
        set {
            setInt("subtitle_shadow_size", min(SubtitleStyle.shadowSizeRange.upperBound,
                max(SubtitleStyle.shadowSizeRange.lowerBound, newValue)))
        }
    }

    // MARK: ASS/SSA style (upstream 1.2.0-beta.4)

    // A second set of the appearance settings, applied by mpv to ASS and SSA tracks. Each falls
    // back to the general default, not to the viewer's own text style, except the size: 100%.
    // Clamped as upstream's setters are, since a synced value may come from either app.

    var subtitleCustomizeAss: Bool {
        get { bool("subtitle_customize_ass", default: false) }
        set { setBool("subtitle_customize_ass", newValue) }
    }

    /// A scale, like `subtitleSize`; the blob carries it as their percentage.
    var assSubtitleSize: Double {
        get { Self.assScale(double("ass_subtitle_size", default: 1.0)) }
        set {
            setDouble("ass_subtitle_size", min(AssSubtitleStyle.sizeRange.upperBound, max(AssSubtitleStyle.sizeRange.lowerBound, newValue)))
        }
    }

    nonisolated static func assScale(_ stored: Double) -> Double {
        let scale = stored > 3 ? stored / 100 : stored
        return min(AssSubtitleStyle.sizeRange.upperBound, max(AssSubtitleStyle.sizeRange.lowerBound, scale))
    }

    var assSubtitleVerticalOffset: Double {
        get { clampedOffset(double("ass_subtitle_vertical_offset", default: 0)) }
        set { setDouble("ass_subtitle_vertical_offset", clampedOffset(newValue)) }
    }

    private func clampedOffset(_ offset: Double) -> Double {
        min(SubtitlePlacement.offsetRange.upperBound, max(SubtitlePlacement.offsetRange.lowerBound, offset))
    }

    var assSubtitleBold: Bool {
        get { bool("ass_subtitle_bold", default: false) }
        set { setBool("ass_subtitle_bold", newValue) }
    }

    var assSubtitleTextColor: String {
        get { string("ass_subtitle_text_color", default: "#FFFFFFFF") }
        set { setString("ass_subtitle_text_color", newValue) }
    }

    var assSubtitleBackgroundColor: String {
        get { string("ass_subtitle_background_color", default: "#00000000") }
        set { setString("ass_subtitle_background_color", newValue) }
    }

    var assSubtitleOutlineEnabled: Bool {
        get { bool("ass_subtitle_outline_enabled", default: true) }
        set { setBool("ass_subtitle_outline_enabled", newValue) }
    }

    var assSubtitleOutlineColor: String {
        get { string("ass_subtitle_outline_color", default: "#FF000000") }
        set { setString("ass_subtitle_outline_color", newValue) }
    }

    var assSubtitleOutlineWidth: Int {
        get { SubtitleStyle.clampedOutlineWidth(int("ass_subtitle_outline_width", default: SubtitleStyle.outlineWidthDefault)) }
        set { setInt("ass_subtitle_outline_width", SubtitleStyle.clampedOutlineWidth(newValue)) }
    }

    var assSubtitleFontId: String {
        get { SubtitleFontStore.shared.currentId(string("ass_subtitle_font_id", default: SubtitleFonts.defaultId)) }
        set { setString("ass_subtitle_font_id", newValue) }
    }

    var assSubtitleBackgroundRadius: Int {
        get { min(SubtitleStyle.backgroundRadiusMax, max(0, int("ass_subtitle_background_radius", default: 0))) }
        set { setInt("ass_subtitle_background_radius", min(SubtitleStyle.backgroundRadiusMax, max(0, newValue))) }
    }

    var assSubtitleShadowEnabled: Bool {
        get { bool("ass_subtitle_shadow_enabled", default: false) }
        set { setBool("ass_subtitle_shadow_enabled", newValue) }
    }

    var assSubtitleShadowOpacity: Int {
        get { min(100, max(0, int("ass_subtitle_shadow_opacity", default: SubtitleStyle.shadowOpacityDefault))) }
        set { setInt("ass_subtitle_shadow_opacity", min(100, max(0, newValue))) }
    }

    var assSubtitleShadowSize: Int {
        get {
            min(SubtitleStyle.shadowSizeRange.upperBound, max(SubtitleStyle.shadowSizeRange.lowerBound,
                int("ass_subtitle_shadow_size", default: SubtitleStyle.shadowSizeDefault)))
        }
        set {
            setInt("ass_subtitle_shadow_size", min(SubtitleStyle.shadowSizeRange.upperBound,
                max(SubtitleStyle.shadowSizeRange.lowerBound, newValue)))
        }
    }

    /// Upstream's `resetAssSubtitleAppearance`: every ASS key back to its default, the switch too.
    func resetAssSubtitleAppearance() {
        for key in [
            "subtitle_customize_ass", "ass_subtitle_size", "ass_subtitle_vertical_offset", "ass_subtitle_bold",
            "ass_subtitle_text_color", "ass_subtitle_background_color", "ass_subtitle_outline_enabled",
            "ass_subtitle_outline_color", "ass_subtitle_outline_width", "ass_subtitle_font_id",
            "ass_subtitle_background_radius", "ass_subtitle_shadow_enabled", "ass_subtitle_shadow_opacity",
            "ass_subtitle_shadow_size",
        ] {
            remove(key)
        }
    }

    /// Upstream's `resetSubtitleAppearance`: the look, not the languages. The HDR colour and
    /// brightness are reset in place of the text colour when `hdrText` is set — the editor opened
    /// from an HDR picture edits those.
    func resetSubtitleAppearance(hdrText: Bool = false) {
        subtitleSize = 1.0
        subtitleVerticalOffset = 0
        subtitleBold = false
        if hdrText {
            subtitleHDRTextColor = "#FFFFFFFF"
            subtitleHDRBrightness = SubtitleStyle.hdrBrightnessDefault
        } else {
            subtitleTextColor = "#FFFFFFFF"
        }
        subtitleBackgroundColor = "#00000000"
        subtitleOutlineEnabled = true
        subtitleOutlineColor = "#FF000000"
        subtitleOutlineWidth = 2
        subtitleFontId = SubtitleFonts.defaultId
        subtitleBackgroundRadius = 0
        subtitleShadowEnabled = false
        subtitleShadowOpacity = SubtitleStyle.shadowOpacityDefault
        subtitleShadowSize = SubtitleStyle.shadowSizeDefault
    }

    // MARK: - Plugins

    var pluginsEnabled: Bool {
        get { bool("plugins_enabled", default: false) }
        set { setBool("plugins_enabled", newValue) }
    }

    var groupPluginStreamsByRepository: Bool {
        get { bool("group_streams_by_repository", default: false) }
        set { setBool("group_streams_by_repository", newValue) }
    }

    var subtitleOrganizationMode: SubtitleOrganizationMode {
        get { option("subtitle_organization_mode", default: .byLanguage) }
        set { setOption("subtitle_organization_mode", newValue) }
    }

    // MARK: - Auto-play & next episode

    /// "Fallback to next matching source on failure" — see `SourceFallback`.
    var streamAutoPlayFallbackOnFailure: Bool {
        get { bool("stream_auto_play_fallback_on_failure", default: false) }
        set { setBool("stream_auto_play_fallback_on_failure", newValue) }
    }

    /// "Sources to try on failure": further sources after the auto-selected one, 1–10.
    var streamAutoPlayFallbackMaxSources: Int {
        get {
            let range = SourceFallback.maxSourcesRange
            return min(range.upperBound, max(range.lowerBound,
                int("stream_auto_play_fallback_max_sources", default: SourceFallback.defaultMaxSources)))
        }
        set { setInt("stream_auto_play_fallback_max_sources", newValue) }
    }

    /// "Time for a source to start": 5–45 s in steps of 5.
    var streamAutoPlayFallbackStartupTimeoutSeconds: Int {
        get {
            let range = SourceFallback.startupTimeoutRange
            return min(range.upperBound, max(range.lowerBound,
                int("stream_auto_play_fallback_startup_timeout_seconds", default: SourceFallback.defaultStartupTimeoutSeconds)))
        }
        set { setInt("stream_auto_play_fallback_startup_timeout_seconds", newValue) }
    }

    var streamAutoPlayFallbackActive: Bool {
        SourceFallback.isActive(
            enabled: streamAutoPlayFallbackOnFailure,
            mode: streamAutoPlayMode,
            engineSwitchOnError: autoSwitchInternalPlayerOnError
        )
    }

    var streamAutoPlayMode: StreamAutoPlayMode {
        get { option("stream_auto_play_mode", default: .off) }
        set { setOption("stream_auto_play_mode", newValue) }
    }

    var streamAutoPlaySource: StreamAutoPlaySource {
        get { option("stream_auto_play_source", default: .allSources) }
        set { setOption("stream_auto_play_source", newValue) }
    }

    /// Upstream's `stream_auto_play_selected_addons` / `_plugins`: names, empty meaning all.
    var streamAutoPlaySelectedAddons: [String] {
        get { stringList("stream_auto_play_selected_addons") }
        set { setStringList("stream_auto_play_selected_addons", newValue.sorted()) }
    }

    var streamAutoPlaySelectedPlugins: [String] {
        get { stringList("stream_auto_play_selected_plugins") }
        set { setStringList("stream_auto_play_selected_plugins", newValue.sorted()) }
    }

    var streamAutoPlayDebridFilter: StreamAutoPlayDebridFilter {
        get { option("stream_auto_play_debrid_filter", default: .off) }
        set { setOption("stream_auto_play_debrid_filter", newValue) }
    }

    var streamAutoPlayRegex: String {
        get { string("stream_auto_play_regex", default: "") }
        set { setString("stream_auto_play_regex", newValue) }
    }

    /// One of `StreamAutoPlayPolicy.timeoutValues`; `unlimitedTimeout` is "Unlimited". A stored
    /// value the slider cannot show reads as the nearest one, as upstream migrates it.
    var streamAutoPlayTimeoutSeconds: Int {
        get { StreamAutoPlayPolicy.normalizedTimeout(int("stream_auto_play_timeout_seconds", default: 10)) }
        set { setInt("stream_auto_play_timeout_seconds", newValue) }
    }

    /// Target resolution for `StreamAutoPlayMode.preferredQuality`.
    var autoPlayPreferredQuality: String {
        get { string("stream_auto_play_preferred_quality", default: "1080p") }
        set { setString("stream_auto_play_preferred_quality", newValue) }
    }

    var autoPlayNextEpisodeEnabled: Bool {
        get { bool("stream_auto_play_next_episode_enabled", default: true) }
        set { setBool("stream_auto_play_next_episode_enabled", newValue) }
    }

    var autoPlayNextEpisodeFallbackEnabled: Bool {
        get { bool("stream_auto_play_next_episode_fallback_enabled", default: true) }
        set { setBool("stream_auto_play_next_episode_fallback_enabled", newValue) }
    }

    var preferBingeGroupNextEpisode: Bool {
        get { bool("stream_auto_play_prefer_bingegroup_next_episode", default: true) }
        set { setBool("stream_auto_play_prefer_bingegroup_next_episode", newValue) }
    }

    var reuseBingeGroup: Bool {
        get { bool("stream_auto_play_reuse_binge_group", default: true) }
        set { setBool("stream_auto_play_reuse_binge_group", newValue) }
    }

    var nextEpisodeThresholdMode: NextEpisodeThresholdMode {
        get { option("next_episode_threshold_mode", default: .percent) }
        set { setOption("next_episode_threshold_mode", newValue) }
    }

    /// Upstream's `next_episode_threshold_percent_v2`: a float in half steps, 97–100, 99 by
    /// default (`normalizeHalfStep`). It only times the next-episode card; when a video counts as
    /// watched is `WatchedThreshold.standard`. Until 1.0.78 this was an `Int` from 50 to 100 that
    /// also decided "watched", under the same key, so each app read the other's choice for a
    /// different purpose. A stored `Int` from then is read and clamped into the range.
    var nextEpisodeThresholdPercent: Double {
        get { NextEpisodeThreshold.percent(storedNumber("next_episode_threshold_percent_v2")) }
        set { setDouble("next_episode_threshold_percent_v2", NextEpisodeThreshold.percent(newValue)) }
    }

    /// `next_episode_threshold_minutes_before_end_v2`: half steps, 0–3.5, 2 by default.
    var nextEpisodeThresholdMinutesBeforeEnd: Double {
        get { NextEpisodeThreshold.minutes(storedNumber("next_episode_threshold_minutes_before_end_v2")) }
        set { setDouble("next_episode_threshold_minutes_before_end_v2", NextEpisodeThreshold.minutes(newValue)) }
    }

    /// A number stored as either `Double` or the `Int` older builds wrote.
    private func storedNumber(_ key: String) -> Double? {
        switch storedValue(key) {
        case let value as Double: return value
        case let value as Int: return Double(value)
        case let value as NSNumber: return value.doubleValue
        default: return nil
        }
    }

    // MARK: - Link reuse

    /// `stream_reuse_last_link_enabled`: reopen a title within the window and play the link it
    /// last played from. Off by default, as upstream reads it. See `LastStreamLink`.
    var reuseLastLinkEnabled: Bool {
        get { bool("stream_reuse_last_link_enabled", default: false) }
        set { setBool("stream_reuse_last_link_enabled", newValue) }
    }

    /// `stream_reuse_last_link_cache_hours`, 1–168, 24 by default as upstream reads it.
    var reuseLastLinkCacheHours: Int {
        get {
            let range = LastStreamLinkStore.hoursRange
            return min(range.upperBound, max(range.lowerBound, int("stream_reuse_last_link_cache_hours", default: 24)))
        }
        set { setInt("stream_reuse_last_link_cache_hours", newValue) }
    }

    // MARK: - Overlays

    var skipIntroEnabled: Bool {
        get { bool("skip_intro_enabled", default: true) }
        set { setBool("skip_intro_enabled", newValue) }
    }

    var pauseOverlayEnabled: Bool {
        get { bool("pause_overlay_enabled", default: true) }
        set { setBool("pause_overlay_enabled", newValue) }
    }

    var loadingOverlayEnabled: Bool {
        get { bool("loading_overlay_enabled", default: true) }
        set { setBool("loading_overlay_enabled", newValue) }
    }

    /// "Show Chapters" (`exo_chapters_enabled`, off by default): the chapter button, the marks on
    /// the progress bar and the chapter title, on every engine — upstream 1.2.0-beta.1, where it
    /// stopped being an ExoPlayer-only switch. Chapters are still read for skip intro when off.
    var chaptersEnabled: Bool {
        get { bool("exo_chapters_enabled", default: false) }
        set { setBool("exo_chapters_enabled", newValue) }
    }

    /// "Show Chapter Title": the current chapter's name above the progress bar and in the seek
    /// readout. On by default; only meaningful while chapters are shown.
    var chapterTitleEnabled: Bool {
        get { bool("chapter_title_enabled", default: true) }
        set { setBool("chapter_title_enabled", newValue) }
    }

    var showPlayerLoadingStatus: Bool {
        get { bool("show_player_loading_status", default: true) }
        set { setBool("show_player_loading_status", newValue) }
    }

    var osdClockEnabled: Bool {
        get { bool("osd_clock_enabled", default: false) }
        set { setBool("osd_clock_enabled", newValue) }
    }

    var parentalGuideEnabled: Bool {
        get { bool("parental_guide_enabled", default: false) }
        set { setBool("parental_guide_enabled", newValue) }
    }

    var stillWatchingEnabled: Bool {
        get { bool("still_watching_enabled", default: true) }
        set { setBool("still_watching_enabled", newValue) }
    }

    var stillWatchingEpisodeThreshold: Int {
        get { int("still_watching_episode_threshold", default: 3) }
        set { setInt("still_watching_episode_threshold", newValue) }
    }

    // MARK: - Buffering

    // MARK: - Network

    // MARK: - External player

    /// Which external app a hand-off targets. Empty means "ask me".
    var preferredExternalPlayer: String {
        get { string("preferred_external_player", default: "") }
        set { setString("preferred_external_player", newValue) }
    }

    var externalPlayerForwardSubtitles: Bool {
        get { bool("external_player_forward_subtitles", default: true) }
        set { setBool("external_player_forward_subtitles", newValue) }
    }

    // MARK: - Diagnostics

    var verboseLoggingEnabled: Bool {
        get { bool("verbose_logging_enabled", default: false) }
        set { setBool("verbose_logging_enabled", newValue) }
    }

    // MARK: - Derived

    /// Returns true when playback at `position` of `duration` should trigger the next episode:
    /// upstream's `shouldShowNextEpisodeCard`, outros included (see `NextEpisodeThreshold`).
    func shouldAdvanceToNextEpisode(
        position: Double, duration: Double, segments: [SkipSegment] = []
    ) -> Bool {
        NextEpisodeThreshold.shouldShowCard(
            position: position, duration: duration, segments: segments,
            mode: nextEpisodeThresholdMode,
            percent: nextEpisodeThresholdPercent,
            minutesBeforeEnd: nextEpisodeThresholdMinutesBeforeEnd
        )
    }

    /// How early to warm the next episode's source list.
    ///
    /// Two minutes, which is long enough for every addon to answer and short enough that
    /// abandoning a film halfway does not spend a round of requests on an episode nobody
    /// reaches. The `StremioClient` cache holds for five minutes, so a warm this early is still
    /// fresh when the card is pressed.
    var nextEpisodePrefetchLead: Double { 120 }

    /// Whether the next episode's sources should be warmed now.
    ///
    /// The lead alone was the whole condition, and that was wrong for anyone who moved the card's
    /// own threshold: *Minutes before end* can be set to five or ten, so the card sat on screen
    /// for minutes before the warm began — which is precisely what the prefetch exists to
    /// prevent. So the card's own rule is asked **one lead ahead**, and the flat lead stays as a
    /// floor for a percentage threshold that lands later than it.
    func shouldPrefetchNextEpisode(
        position: Double, duration: Double, segments: [SkipSegment] = []
    ) -> Bool {
        guard duration > 0 else { return false }
        if duration - position <= nextEpisodePrefetchLead { return true }
        return shouldAdvanceToNextEpisode(
            position: position + nextEpisodePrefetchLead, duration: duration, segments: segments
        )
    }
}

/// When the next-episode card appears: upstream's `PlayerNextEpisodeRules.shouldShowNextEpisodeCard`
/// and the ranges its settings are read in (`normalizeHalfStep`).
///
/// With IntroDB outro data the card follows the outro rather than the percentage — at the outro's
/// start when the outro runs to the end of the file, at the viewer's threshold when there is more
/// than that after it (a scene, a preview). That rule is older than 0.8.9 upstream and was never
/// ported: here the card ignored outros until 1.0.78. An outro starting after this file ends comes
/// from a longer release and is ignored (7154bd05f). Post-credits scenes are not considered: on
/// series they are only ever inferred, which this port declines (`PostCreditsScene`).
enum NextEpisodeThreshold {
    static let percentRange: ClosedRange<Double> = 97...100
    static let defaultPercent: Double = 99
    static let minutesRange: ClosedRange<Double> = 0...3.5
    static let defaultMinutes: Double = 2
    /// `END_OF_VIDEO_EPSILON_MS`.
    static let endOfVideoEpsilon: Double = 1

    static func percent(_ value: Double?) -> Double {
        halfStep(value ?? defaultPercent, in: percentRange)
    }

    static func minutes(_ value: Double?) -> Double {
        halfStep(value ?? defaultMinutes, in: minutesRange)
    }

    /// `normalizeHalfStep`: to the nearest half, inside the range.
    static func halfStep(_ value: Double, in range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.upperBound }
        return min(range.upperBound, max(range.lowerBound, (value * 2).rounded() / 2))
    }

    static func shouldShowCard(
        position: Double,
        duration: Double,
        segments: [SkipSegment],
        mode: NextEpisodeThresholdMode,
        percent: Double,
        minutesBeforeEnd: Double
    ) -> Bool {
        // A duration below the current position is not a valid end-of-video signal.
        if duration > 0, position > duration + endOfVideoEpsilon { return false }
        guard duration > 0 else { return false }
        let percent = halfStep(percent, in: percentRange)
        let minutes = halfStep(minutesBeforeEnd, in: minutesRange)

        func userThresholdReached() -> Bool {
            switch mode {
            case .percent: return position / duration >= percent / 100
            case .minutesBeforeEnd: return duration - position <= minutes * 60
            }
        }

        let outros = segments.filter { $0.kind == .outro && $0.start.isFinite && $0.start < duration }
        guard !outros.isEmpty, let latestEnd = outros.map(\.end).max(),
              let earliestStart = outros.map(\.start).min()
        else { return userThresholdReached() }

        let userThresholdFromEnd: Double
        switch mode {
        case .percent: userThresholdFromEnd = (1 - percent / 100) * duration
        case .minutesBeforeEnd: userThresholdFromEnd = minutes * 60
        }
        // Something follows the outro that is longer than the viewer's window: let it play.
        if duration - latestEnd > userThresholdFromEnd { return userThresholdReached() }
        // The outro runs to the end: the card comes with it.
        return position >= earliestStart
    }
}

/// The style the in-player appearance panel edits: the text style, or upstream's ASS/SSA style
/// while an ASS track plays on mpv (`SubtitleStyleSidePanel`, 1.2.0-beta.4: edits go to the
/// `ass_` keys whenever the ASS style is the one in effect).
@MainActor
struct SubtitleStyleEditor {
    let player: PlayerSettingsStore
    let ass: Bool

    /// Upstream shows only size and delay for an ASS track until "Customize ASS/SSA" is on: the
    /// rest would have no effect while the file's own style is kept.
    var editsFullStyle: Bool { !ass || player.subtitleCustomizeAss }

    var size: Double {
        get { ass ? player.assSubtitleSize : player.subtitleSize }
        nonmutating set { if ass { player.assSubtitleSize = newValue } else { player.subtitleSize = newValue } }
    }

    var verticalOffset: Double {
        get { ass ? player.assSubtitleVerticalOffset : player.subtitleVerticalOffset }
        nonmutating set { if ass { player.assSubtitleVerticalOffset = newValue } else { player.subtitleVerticalOffset = newValue } }
    }

    var bold: Bool {
        get { ass ? player.assSubtitleBold : player.subtitleBold }
        nonmutating set { if ass { player.assSubtitleBold = newValue } else { player.subtitleBold = newValue } }
    }

    var textColor: String {
        get { ass ? player.assSubtitleTextColor : player.subtitleTextColor }
        nonmutating set { if ass { player.assSubtitleTextColor = newValue } else { player.subtitleTextColor = newValue } }
    }

    var backgroundColor: String {
        get { ass ? player.assSubtitleBackgroundColor : player.subtitleBackgroundColor }
        nonmutating set { if ass { player.assSubtitleBackgroundColor = newValue } else { player.subtitleBackgroundColor = newValue } }
    }

    var outlineEnabled: Bool {
        get { ass ? player.assSubtitleOutlineEnabled : player.subtitleOutlineEnabled }
        nonmutating set { if ass { player.assSubtitleOutlineEnabled = newValue } else { player.subtitleOutlineEnabled = newValue } }
    }

    var fontId: String {
        get { ass ? player.assSubtitleFontId : player.subtitleFontId }
        nonmutating set { if ass { player.assSubtitleFontId = newValue } else { player.subtitleFontId = newValue } }
    }

    var backgroundRadius: Int {
        get { ass ? player.assSubtitleBackgroundRadius : player.subtitleBackgroundRadius }
        nonmutating set { if ass { player.assSubtitleBackgroundRadius = newValue } else { player.subtitleBackgroundRadius = newValue } }
    }

    var shadowEnabled: Bool {
        get { ass ? player.assSubtitleShadowEnabled : player.subtitleShadowEnabled }
        nonmutating set { if ass { player.assSubtitleShadowEnabled = newValue } else { player.subtitleShadowEnabled = newValue } }
    }

    var shadowOpacity: Int {
        get { ass ? player.assSubtitleShadowOpacity : player.subtitleShadowOpacity }
        nonmutating set { if ass { player.assSubtitleShadowOpacity = newValue } else { player.subtitleShadowOpacity = newValue } }
    }

    var shadowSize: Int {
        get { ass ? player.assSubtitleShadowSize : player.subtitleShadowSize }
        nonmutating set { if ass { player.assSubtitleShadowSize = newValue } else { player.subtitleShadowSize = newValue } }
    }

    func reset() {
        if ass { player.resetAssSubtitleAppearance() } else { player.resetSubtitleAppearance() }
    }
}
