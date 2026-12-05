import Foundation
import AVFoundation
import SwiftUI

// MARK: - Cues

/// One timed subtitle line, after parsing.
struct SubtitleCue: Hashable, Identifiable, Sendable {
    let start: Double
    let end: Double
    let text: String
    var id: String { "\(start)-\(end)-\(text.hashValue)" }

    func contains(_ time: Double) -> Bool { time >= start && time < end }
}

/// Parses the two formats addons actually serve: SubRip and WebVTT. Both are cue lists with a
/// `HH:MM:SS,mmm --> HH:MM:SS,mmm` timing line, so one scanner handles them.
enum SubtitleParser {
    static func parse(_ raw: String) -> [SubtitleCue] {
        // Strip a BOM and normalise line endings before splitting.
        let normalized = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var cues: [SubtitleCue] = []
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }

            // WebVTT header and NOTE/STYLE/REGION blocks carry no cue.
            let first = lines[0].uppercased()
            if first.hasPrefix("WEBVTT") || first.hasPrefix("NOTE")
                || first.hasPrefix("STYLE") || first.hasPrefix("REGION") { continue }

            guard let timingIndex = lines.firstIndex(where: { $0.contains("-->") }),
                  let (start, end) = timings(in: lines[timingIndex])
            else { continue }

            let body = lines[(timingIndex + 1)...].joined(separator: "\n")
            let text = stripMarkup(body)
            guard !text.isEmpty, end > start else { continue }
            cues.append(SubtitleCue(start: start, end: end, text: text))
        }
        return cues.sorted { $0.start < $1.start }
    }

    private static func timings(in line: String) -> (Double, Double)? {
        let parts = line.components(separatedBy: "-->")
        guard parts.count >= 2 else { return nil }
        // A WebVTT timing line can carry cue settings after the end stamp ("align:start").
        let endToken = parts[1].trimmingCharacters(in: .whitespaces)
            .components(separatedBy: " ").first ?? ""
        guard let start = seconds(parts[0].trimmingCharacters(in: .whitespaces)),
              let end = seconds(endToken) else { return nil }
        return (start, end)
    }

    /// `HH:MM:SS,mmm`, `HH:MM:SS.mmm` or `MM:SS.mmm`.
    private static func seconds(_ stamp: String) -> Double? {
        let cleaned = stamp.replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.components(separatedBy: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total: Double = 0
        for part in parts {
            guard let value = Double(part) else { return nil }
            total = total * 60 + value
        }
        return total
    }

    /// Cue payloads carry HTML-ish tags and, for SSA-converted files, `{\an8}` overrides.
    private static func stripMarkup(_ text: String) -> String {
        var result = text
        for pattern in [#"<[^>]+>"#, #"\{[^}]*\}"#] {
            result = result.replacingOccurrences(
                of: pattern, with: "", options: .regularExpression
            )
        }
        return result
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Styling

/// The subtitle appearance settings, resolved into drawable values.
///
/// Two consumers: the custom overlay that renders addon-supplied SRT/VTT, and
/// `AVPlayerItem.textStyleRules`, which is the only lever AVKit gives for tracks embedded in
/// the stream itself.
struct SubtitleStyle: Equatable {
    var sizeScale: Double = 1.0
    var bold: Bool = false
    var textColor: Color = .white
    var backgroundColor: Color = .clear
    var outlineEnabled: Bool = true
    var outlineColor: Color = .black
    var outlineWidth: Double = Double(SubtitleStyle.outlineWidthDefault)
    /// How bright the subtitle file's own colours are drawn: the HDR style's dimming, 1 otherwise
    /// (upstream's `fileColorBrightness`).
    var fileColorBrightness: Double = 1
    var verticalOffset: Double = 0
    /// What mpv applies when the selected track is ASS or SSA, in place of the fields above.
    /// Only mpv reads it: the other engines have no ASS renderer to style.
    var ass = AssSubtitleStyle()
    /// Drop the sound effects and speaker labels an SDH track carries. Both engines honour it,
    /// by different means: mpv has a native filter for its embedded tracks, and sidecar files
    /// are drawn by Nuvio, so those go through `SubtitleSDHFilter`.
    var stripsSDH: Bool = false
    /// Whether an HDR or Dolby Vision picture gets its own colour and brightness.
    var hdrStyleEnabled: Bool = false
    var hdrTextColor: Color = .white
    /// 0–100. See `hdrBrightnessFactor`.
    var hdrBrightness: Double = SubtitleStyle.hdrBrightnessDefault
    /// `SubtitleFonts` id. See `SubtitleFontStore`.
    var fontId: String = SubtitleFonts.defaultId
    /// Background corner radius, 0–24, at the 24 pt reference size.
    var backgroundRadius: Double = 0
    var shadowEnabled: Bool = false
    /// 0–100 %.
    var shadowOpacity: Double = Double(SubtitleStyle.shadowOpacityDefault)
    /// 1–8, at the 24 pt reference size.
    var shadowSize: Double = Double(SubtitleStyle.shadowSizeDefault)

    static let `default` = SubtitleStyle()

    /// Upstream's `subtitleStyle.copy(…)` for an ASS track: the ASS fields over this style, which
    /// keeps the SDH filter and the HDR colours.
    func applyingASS() -> SubtitleStyle {
        var style = self
        style.sizeScale = ass.sizeScale
        style.verticalOffset = ass.verticalOffset
        style.bold = ass.bold
        style.textColor = ass.textColor
        style.backgroundColor = ass.backgroundColor
        style.outlineEnabled = ass.outlineEnabled
        style.outlineColor = ass.outlineColor
        style.outlineWidth = ass.outlineWidth
        style.fontId = ass.fontId
        style.backgroundRadius = ass.backgroundRadius
        style.shadowEnabled = ass.shadowEnabled
        style.shadowOpacity = ass.shadowOpacity
        style.shadowSize = ass.shadowSize
        return style
    }

    static let backgroundRadiusMax = 24
    static let outlineWidthRange = 1...5
    static let outlineWidthDefault = 2

    static func clampedOutlineWidth(_ width: Int) -> Int {
        min(max(width, outlineWidthRange.lowerBound), outlineWidthRange.upperBound)
    }
    static let shadowOpacityDefault = 75
    static let shadowSizeRange = 1...8
    static let shadowSizeDefault = 2

    /// Upstream's `usesStyledRenderer`: a font, a background, a shadow or an outline width that
    /// mpv's own renderer cannot draw the way the overlay does, so mpv's text subtitles are drawn
    /// by the overlay. The outline width joined in 1.2.0-beta.2.
    var usesStyledRenderer: Bool {
        fontId != SubtitleFonts.defaultId || backgroundColor.alphaComponent > 0.01 || shadowEnabled
            || (outlineEnabled && Int(outlineWidth.rounded()) != Self.outlineWidthDefault)
    }

    static let hdrBrightnessMin: Double = 0
    static let hdrBrightnessMax: Double = 100
    static let hdrBrightnessDefault: Double = 40

    /// Maps the 0–100 setting onto 30%–100% of full brightness, upstream's curve: at zero the
    /// text is dim rather than invisible, which is the difference between a brightness control
    /// and a way to lose the subtitles altogether.
    static func hdrBrightnessFactor(_ brightness: Double) -> Double {
        (0.7 * min(hdrBrightnessMax, max(hdrBrightnessMin, brightness)) + 30) / 100
    }

    /// How bright the player's chrome is drawn: 1 unless the picture is HDR, the HDR style is on
    /// and the viewer asked for the controls to follow it. Upstream's `playerControlsBrightness`.
    static func playerControlsBrightness(
        isHDRVideo: Bool, hdrStyleEnabled: Bool, dimsControls: Bool, brightness: Double
    ) -> Double {
        guard isHDRVideo, hdrStyleEnabled, dimsControls else { return 1 }
        return hdrBrightnessFactor(brightness)
    }

    /// The style to render with on this picture.
    ///
    /// On an HDR or Dolby Vision picture with the override on, the HDR colour replaces the text
    /// colour and every colour is scaled towards black by the brightness. Alpha is untouched:
    /// dimming a background into invisibility is a different setting from dimming its colour.
    ///
    /// Unchanged on SDR and unchanged with the override off, so the common path returns `self`.
    func forVideo(isHDR: Bool) -> SubtitleStyle {
        guard isHDR, hdrStyleEnabled else { return self }
        let factor = Self.hdrBrightnessFactor(hdrBrightness)
        var dimmed = self
        dimmed.textColor = hdrTextColor.scalingBrightness(by: factor)
        dimmed.backgroundColor = backgroundColor.scalingBrightness(by: factor)
        dimmed.outlineColor = outlineColor.scalingBrightness(by: factor)
        dimmed.fileColorBrightness = factor
        return dimmed
    }

    /// Base size before the viewer's scale. Matches the Compose default of 20sp.
    var fontSize: CGFloat { sp(20) * sizeScale }

    /// AVKit's own rules for legible tracks the container ships with. Only a few attributes
    /// are honoured, so this is deliberately a subset of what the overlay draws.
    var textStyleRules: [AVTextStyleRule] {
        var attributes: [String: Any] = [
            kCMTextMarkupAttribute_RelativeFontSize as String: 100 * sizeScale,
            kCMTextMarkupAttribute_BoldStyle as String: bold
        ]
        if let components = textColor.rgbComponents {
            attributes[kCMTextMarkupAttribute_ForegroundColorARGB as String] =
                [1, components.red, components.green, components.blue]
        }
        if let components = backgroundColor.rgbComponents, backgroundColor.alphaComponent > 0.01 {
            attributes[kCMTextMarkupAttribute_BackgroundColorARGB as String] =
                [backgroundColor.alphaComponent, components.red, components.green, components.blue]
        }
        if outlineEnabled {
            // AVKit exposes edge style but not edge colour or width, so the overlay is the
            // only place those two settings can be honoured exactly.
            attributes[kCMTextMarkupAttribute_CharacterEdgeStyle as String] =
                kCMTextMarkupCharacterEdgeStyle_Uniform as String
        }
        guard let rule = AVTextStyleRule(textMarkupAttributes: attributes) else { return [] }
        return [rule]
    }
}

extension Color {
    /// Parses the `#AARRGGBB` / `#RRGGBB` strings the preference store holds.
    init(argbHex: String) {
        let cleaned = argbHex.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "#", with: "")
        guard let value = UInt64(cleaned, radix: 16) else {
            self = .white
            return
        }
        let hasAlpha = cleaned.count == 8
        let alpha = hasAlpha ? Double((value >> 24) & 0xFF) / 255 : 1
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        self = Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    var rgbComponents: (red: Double, green: Double, blue: Double)? {
        guard let components = UIColor(self).cgColor.components, components.count >= 3 else {
            return nil
        }
        return (Double(components[0]), Double(components[1]), Double(components[2]))
    }

    var alphaComponent: Double {
        Double(UIColor(self).cgColor.alpha)
    }

    /// The same colour scaled towards black, alpha untouched.
    ///
    /// Scaling the components rather than reducing opacity is deliberate: a dimmed-by-alpha
    /// subtitle takes on the colour of whatever is behind it, which on a bright scene is the
    /// opposite of making it comfortable to read.
    func scalingBrightness(by factor: Double) -> Color {
        guard let components = rgbComponents else { return self }
        let scale = min(1, max(0, factor))
        return Color(
            .sRGB,
            red: components.red * scale,
            green: components.green * scale,
            blue: components.blue * scale,
            opacity: alphaComponent
        )
    }
}

// MARK: - Track loading

/// Fetches and parses one external subtitle track.
actor SubtitleLoader {
    static let shared = SubtitleLoader()

    private var cache: [String: [SubtitleCue]] = [:]

    func cues(for subtitle: Subtitle) async throws -> [SubtitleCue] {
        if let cached = cache[subtitle.url] { return cached }
        guard let url = URL(string: subtitle.url) else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }

        // An addon may serve a ZIP under a subtitle URL (upstream d10939d8).
        let body = SubtitleArchive.isZip(data) ? try SubtitleArchive.extract(data, episode: nil).data : data
        let text = Self.decodeSubtitleText(body)
        let cues = SubtitleParser.parse(text)
        cache[subtitle.url] = cues
        return cues
    }

    /// Bytes to readable text: pick the encoding, then repair what the encoding cannot.
    ///
    /// The two halves are separate because they fail differently. Detection answers "which
    /// codepage are these bytes", and `SubtitleMojibake` answers the case where that question
    /// has a correct answer that still renders as `Itâ€™s` — see there for why.
    static func decodeSubtitleText(_ data: Data) -> String {
        SubtitleMojibake.sanitize(decoded(data))
    }

    /// Community SRTs frequently omit their charset, so the bytes are the only clue.
    ///
    /// A fallback chain cannot do this, which is why the one that stood here did not: Windows-1252
    /// assigns a character to very nearly every byte value, so it never fails, and everything
    /// behind it was unreachable. A Cyrillic, Greek or Turkish subtitle run through it does not
    /// error — it yields confident mojibake, which is the failure a viewer actually sees.
    /// Foundation's detector weighs the whole buffer instead of taking the first encoding that
    /// does not throw.
    private static func decoded(_ data: Data) -> String {
        // The byte order mark is dropped rather than decoded. Left in, it becomes a real
        // U+FEFF at the head of the string, and the first thing an SRT file contains is the cue
        // number — so the first cue of every BOM-marked track failed to parse and simply never
        // appeared. Windows editors write a UTF-8 BOM by default, which makes this common.
        if data.starts(with: [0xFF, 0xFE]) {
            return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
        }
        if data.starts(with: [0xFE, 0xFF]) {
            return String(data: data.dropFirst(2), encoding: .utf16BigEndian) ?? ""
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(data: data.dropFirst(3), encoding: .utf8) ?? ""
        }
        // UTF-8 stays ahead of detection: it is the common case and it is self-validating, so a
        // buffer that decodes cleanly is never better served by a guess.
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }

        var converted: NSString?
        let detected = NSString.stringEncoding(
            for: data,
            // The single-byte encodings addons serve subtitles in. Listing them narrows the
            // detector's search without excluding anything else it might recognise.
            encodingOptions: [
                .suggestedEncodingsKey: [
                    String.Encoding.windowsCP1252.rawValue,   // Western European
                    String.Encoding.windowsCP1251.rawValue,   // Cyrillic
                    String.Encoding.windowsCP1253.rawValue,   // Greek
                    String.Encoding.windowsCP1254.rawValue,   // Turkish
                    String.Encoding.windowsCP1250.rawValue,   // Central European
                    String.Encoding.isoLatin1.rawValue,
                    String.Encoding.isoLatin2.rawValue
                ],
                .allowLossyKey: false
            ],
            convertedString: &converted,
            usedLossyConversion: nil
        )
        if detected != 0, let converted { return converted as String }

        // Nothing recognised it. Western European is the likeliest of the remaining guesses and
        // decodes any byte sequence, so this always returns something rather than a blank track.
        return String(data: data, encoding: .windowsCP1252) ?? ""
    }
}

// MARK: - Selection

enum SubtitleSelector {
    /// Applies the viewer's language preferences: preferred first, then secondary, then the
    /// rest — unless they asked to see only their languages.
    /// Both sides of every language comparison go through `MediaLanguage.normalise` first.
    ///
    /// **This was the whole of a silent defect.** The comparison was `lang.hasPrefix(code)` on the
    /// raw strings, so a viewer who chose Spanish and a track tagged `spa`, `esp` or `spn` — which
    /// is what OpenSubtitles, the addon we install by default, serves — did not match at all. Not
    /// ranked lower: *no match*, so the preference found nothing and the viewer landed on whatever
    /// the file listed first. Same for `fr` against `fre`/`fra`, `de` against `ger`/`deu`, `nl`
    /// against `dut`/`nld`. The normaliser for exactly this already existed and this path simply
    /// never called it.
    static func order(
        _ subtitles: [Subtitle],
        preferred: String,
        secondary: String,
        onlyPreferred: Bool
    ) -> [Subtitle] {
        func rank(_ subtitle: Subtitle) -> (language: Int, exactness: Int) {
            if let strength = Self.match(subtitle.lang, against: preferred) {
                return (0, strength == .exact ? 0 : 1)
            }
            if let strength = Self.match(subtitle.lang, against: secondary) {
                return (1, strength == .exact ? 0 : 1)
            }
            return (2, 0)
        }

        let hasPreference = !Self.code(preferred).isEmpty || !Self.code(secondary).isEmpty
        // A track that names no language may well be in the preferred one, so the filter keeps
        // it rather than guess (upstream 83d26625, `isUnknownLanguage`).
        let filtered = onlyPreferred && hasPreference
            ? subtitles.filter { rank($0).language < 2 || Self.isUnknownLanguage($0.lang) }
            : subtitles
        // Enumerate so the sort stays stable: equal-rank tracks keep the addon's own order. The
        // exactness tier sits between the two, so a viewer who chose Brazilian Portuguese gets
        // the `pt-BR` track above the plain `pt` one rather than whichever the addon listed first.
        return filtered.enumerated()
            .sorted { left, right in
                let a = rank(left.element)
                let b = rank(right.element)
                return (a.language, a.exactness, left.offset) < (b.language, b.exactness, right.offset)
            }
            .map(\.element)
    }

    /// A forced track carries only the lines a viewer needs when they already understand the
    /// dialogue: foreign phrases, on-screen signs. Addons do not flag them, so — as upstream
    /// does — the word is looked for in the id, the URL and the addon name.
    nonisolated static func isForced(_ subtitle: Subtitle) -> Bool {
        [subtitle.id, subtitle.url, subtitle.addonName ?? ""]
            .contains { $0.range(of: "forced", options: .caseInsensitive) != nil }
    }

    /// The track to enable without asking, or nil to start with subtitles off.
    ///
    /// `useForced` is the reader for `subtitle_use_forced_subtitles`, a switch that sat in
    /// Playback settings doing nothing. What it means is narrower than its label suggests, and
    /// worth stating: when the audio is **already in the language you read subtitles in**, a full
    /// subtitle track is duplicating the dialogue you can hear, so only a forced track should come
    /// on — and if there is no forced track, nothing should. When the audio is in some other
    /// language the rule inverts: a forced track alone would leave the dialogue untranslated, so
    /// forced tracks are the ones excluded.
    static func autoSelection(
        _ ordered: [Subtitle],
        preferred: String,
        audioLanguage: String? = nil,
        useForced: Bool = false
    ) -> Subtitle? {
        guard !Self.code(preferred).isEmpty else { return nil }
        // Exact region first, then the same language in another one. Partitioned rather than
        // sorted, because `ordered` arrives in the order the picker shows and Swift's sort is not
        // documented as stable — re-sorting would quietly reshuffle equally good tracks.
        let strengths = ordered.compactMap { track in
            Self.match(track.lang, against: preferred).map { ($0, track) }
        }
        let matching = strengths.filter { $0.0 == .exact }.map(\.1)
            + strengths.filter { $0.0 != .exact }.map(\.1)

        guard useForced else { return matching.first }

        let audioIsPreferredLanguage = Self.match(audioLanguage ?? "", against: preferred) != nil

        if audioIsPreferredLanguage {
            return matching.first(where: isForced)
        }
        return matching.first { !isForced($0) } ?? matching.first
    }

    /// Groups tracks for the picker, per `subtitle_organization_mode`.
    static func group(
        _ subtitles: [Subtitle],
        mode: SubtitleOrganizationMode
    ) -> [(title: String, items: [Subtitle])] {
        switch mode {
        case .byLanguage:
            let grouped = Dictionary(grouping: subtitles) { $0.displayLanguage }
            return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
        case .byAddon:
            let grouped = Dictionary(grouping: subtitles) { $0.addonName ?? "Unknown addon" }
            return grouped.keys.sorted().map { ($0, grouped[$0] ?? []) }
        case .flat:
            return [("All subtitles", subtitles)]
        }
    }

    /// How well a track's language answers a preference.
    enum LanguageMatch: Equatable {
        /// The same code, region included.
        case exact
        /// The same language in a different region — `pt` asked for, `pt-BR` offered.
        case language
    }

    /// Whether a track tagged `trackLanguage` satisfies a preference for `preference`, and how
    /// well, or nil when it is a different language.
    ///
    /// Both sides are normalised first, which is the fix: the comparison used to be
    /// `hasPrefix` on the raw strings. The regional half is kept because the old prefix
    /// comparison happened to get it right in one direction — someone who asked for Portuguese
    /// did match a `pt-BR` track — and losing that while fixing the three-letter codes would
    /// trade one silent miss for another.
    nonisolated static func match(
        _ trackLanguage: String, against preference: String
    ) -> LanguageMatch? {
        let wanted = code(preference)
        let track = code(trackLanguage)
        guard !wanted.isEmpty, !track.isEmpty else { return nil }
        if wanted == track { return .exact }
        return base(wanted) == base(track) ? .language : nil
    }

    /// Upstream's `UNKNOWN_LANGUAGE_CODES`: absent, `und`, `unk`, `unknown`.
    nonisolated static func isUnknownLanguage(_ language: String?) -> Bool {
        let value = language?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        return ["", "und", "unk", "unknown"].contains(value)
    }

    /// One language code, canonical and lower-cased, or empty for an absent one.
    nonisolated private static func code(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        return MediaLanguage.normalise(trimmed).lowercased()
    }

    /// The language subtag without its region. The catalogue lists `pt` and `pt-br` as separate
    /// choices on purpose, so the region is dropped for matching and kept for ranking.
    nonisolated private static func base(_ code: String) -> String {
        String(code.split(separator: "-").first ?? "")
    }
}

// MARK: - Syncing by line

/// Correcting subtitle timing by pointing at a line instead of nudging a number.
///
/// Port of upstream's `SubtitleTimingDialog`, and the reason it is worth having is that the
/// alternative does not work on a remote: a subtitle file that is four and a half seconds out
/// takes eighteen presses of a 0.25s step to correct, with the picture obscured by the panel the
/// whole time. Pointing at the line being spoken is one press.
///
/// The arithmetic is one subtraction, which upstream's fix wrote as `VideoMs − subtitleDelayMs`.
/// The part that needs care is *which* lines to offer: they have to be found at the position the
/// cue list is currently being read at, not at the playback clock, or the list walks away from
/// the viewer by exactly the delay they are trying to correct.
enum SubtitleSyncByLine {
    /// How many lines to show either side of the current one. Enough to find the line just spoken
    /// on a badly-timed file, few enough to stay on one screen at remote-reading distance.
    static let radius = 6

    /// The delay that would put `cue` on screen at `videoTime`.
    ///
    /// Positive means later, matching mpv's `sub-delay`. Clamped to the same limit the stepper
    /// uses, so the two controls cannot disagree about what is reachable.
    static func delay(
        toPlay cue: SubtitleCue, at videoTime: Double, limit: Double
    ) -> Double {
        min(limit, max(-limit, videoTime - cue.start))
    }

    /// The lines to offer, and which of them is the current one.
    ///
    /// - Parameter cueClock: the playback position *minus* the delay already applied — the point
    ///   in the subtitle file currently being read. Passing the raw playback clock instead is the
    ///   bug upstream fixed on 27 September.
    static func candidates(
        in cues: [SubtitleCue], cueClock: Double, radius: Int = radius
    ) -> (lines: [SubtitleCue], currentIndex: Int) {
        guard !cues.isEmpty else { return ([], 0) }
        let ordered = cues.sorted { $0.start < $1.start }
        // The line being spoken, or the next one due — never the last one that finished, because
        // on a file that is running early that is already the wrong answer.
        let anchor = ordered.firstIndex { $0.end > cueClock } ?? ordered.count - 1
        let lower = max(0, anchor - radius)
        let upper = min(ordered.count - 1, anchor + radius)
        return (Array(ordered[lower...upper]), anchor - lower)
    }

    /// How the offer reads on screen: the line, and what choosing it would do.
    static func offsetLabel(for cue: SubtitleCue, at videoTime: Double) -> String {
        let seconds = videoTime - cue.start
        if abs(seconds) < 0.05 { return "0.0s" }
        return String(format: "%+.1fs", seconds)
    }
}

// MARK: - Where the line sits

/// How far above the bottom of the picture a subtitle is drawn, for both renderers.
///
/// There are two of them — mpv draws the muxed tracks, this app draws the addon ones — and they
/// had been given the same stored number in two different units. The overlay read it as display
/// points; mpv read it as *tenths of a percent of frame height*, which is roughly half as much.
/// So the one control moved one renderer twice as far as the other, and on the engine most
/// viewers use it barely moved at all. Reported as exactly that: the position presets "change
/// almost nothing".
///
/// Worse, both started high. The overlay reserved `dp(60)` and mpv was pinned to `sub-pos=90`,
/// each lifting the line about a tenth of the picture **permanently**, to clear a transport bar
/// that is hidden almost all of the time. That is what "a bit high" was.
///
/// So: one baseline, mpv's own, which is what the rest of the world is calibrated against. One
/// unit, display points, converted per renderer. And the transport allowance is paid only while
/// the transport is actually on screen.
enum SubtitlePlacement {
    /// mpv's stock `sub-margin-y`, in its own 720-high script space — about 3% of the picture,
    /// and the position essentially every other player puts a subtitle at.
    static let baseInset: Double = 17

    /// Lifted by this much while the transport is up, which is where the old permanent value
    /// came from. Paying it on a timer rather than always is the whole of the fix.
    static let controlsLift: Double = 60

    /// mpv measures its subtitle margin in a 720-high script space; the overlay measures in
    /// `dp`, which is two points of a 1080-high screen. One display point is `2/1080` of the
    /// height, one mpv unit is `1/720`, so a `dp` is `2/1080 × 720` mpv units.
    static let mpvUnitsPerPoint: Double = 2.0 / 1080.0 * 720.0

    /// Lifted by this much while the hidden-controls seek readout is up.
    ///
    /// That readout is drawn bottom-**centre** — `tvSafeVertical + dp(24)` of bottom padding and
    /// about 60dp tall, so it occupies roughly 48–108dp — which is exactly the band a subtitle
    /// sits in. It is the only one of our bottom overlays that does, and the measurement is why
    /// the other two are absent: the skip card clears 116dp and the post-play card 110dp, both
    /// placed there to stay off the transport, so both already sit *above* a resting subtitle.
    /// Upstream lifts for all four because their cards are laid out against a scaffold that
    /// reserves room for the control row; ours float over the picture and were given the
    /// clearance directly.
    static let seekReadoutLift: Double = 91

    /// Clamped so a stored value from a future build — or a viewer holding the stepper down —
    /// cannot park the line off the top of the picture or behind the bottom edge.
    static let offsetRange: ClosedRange<Double> = -100...300

    /// What stands between the line and the bottom of the picture right now.
    struct Obstructions: Equatable {
        /// The transport is on screen.
        var controls = false
        /// The compact seek readout is on screen, which happens only with the transport down.
        var seekReadout = false
        /// The viewer has the subtitle appearance panel open, so **nothing** is lifted.
        ///
        /// This is the half of the rule that is easy to miss and does the most for the control:
        /// the panel is open precisely because they are moving the line, and measuring from a
        /// lifted baseline shows them a position the film will not have. Upstream reached the
        /// same conclusion in 1.1.0-beta.7 — *"lift is disabled so the configured bottom offset
        /// is shown and can be previewed while adjusting it"*.
        var previewingOffset = false
    }

    /// How far above the bottom edge the line sits, in dp.
    ///
    /// The lift is the **largest** clearance in force, never their sum: two overlays in the same
    /// band need the line clear of the taller one, and adding them would throw it into the middle
    /// of the picture.
    static func inset(offset: Double, obstructions: Obstructions = .init()) -> Double {
        let clamped = min(offsetRange.upperBound, max(offsetRange.lowerBound, offset))
        let lift = obstructions.previewingOffset ? 0 : max(
            obstructions.controls ? controlsLift : 0,
            obstructions.seekReadout ? seekReadoutLift : 0
        )
        return max(0, baseInset + clamped + lift)
    }

    /// How long a deferred drop waits for a line change before giving up and dropping anyway.
    ///
    /// Upstream's three seconds. A still frame with one long cue on it would otherwise hold the
    /// line high indefinitely, which is the opposite failure and just as visible.
    static let dropTimeout: Double = 3

    /// Whether the line may move to `target` now, or must stay at `applied` until the cue changes.
    ///
    /// Raising is immediate: the overlay that caused it is already on screen and the line has to
    /// get out of its way. **Lowering is not**, and that asymmetry is the whole rule — the
    /// transport hides on its own timer, usually in the middle of a sentence somebody is reading,
    /// and dropping the line then slides the words out from under their eyes. Waiting for the
    /// next cue moves it between lines instead, where nobody is looking.
    ///
    /// `isImmediate` covers the cases with no reading to protect: the appearance panel, where the
    /// position *is* what is being looked at, and a picture with no cue on it at all.
    /// When a drop needs no waiting at all. Port of upstream's `shouldApplySubtitleLiftImmediately`
    /// (1.1.0-beta.9), which revised the rule above: once the transport has actually gone, the
    /// line comes down at once. Holding it there left a subtitle floating over an empty band of
    /// picture for a whole cue, which read as a bug rather than as courtesy. The hold now only
    /// covers drops while the controls are still drawn — the seek readout leaving, say.
    static func dropsImmediately(isPlaying: Bool, previewing: Bool, controlsVisible: Bool) -> Bool {
        !isPlaying || previewing || !controlsVisible
    }

    static func settledLift(
        target: Double,
        applied: Double,
        isImmediate: Bool,
        hasCueOnScreen: Bool,
        hasWaitedOut: Bool
    ) -> Double {
        guard target < applied, hasCueOnScreen, !isImmediate, !hasWaitedOut else { return target }
        return applied
    }

    /// The same distance, in the units `sub-margin-y` takes.
    static func mpvMarginY(offset: Double, obstructions: Obstructions = .init()) -> Double {
        inset(offset: offset, obstructions: obstructions) * mpvUnitsPerPoint
    }
}

/// Upstream's separate ASS/SSA subtitle style (1.2.0-beta.4, 233dd1f3b and 8ce69c2a1).
///
/// A styled track keeps its own fonts, colours and sign placement unless the viewer asks
/// otherwise: its size alone is applied when it differs from 100%, and everything when
/// "Customize ASS/SSA" is on. Defaults are the general ones except the size, 100% rather than the
/// text tracks' own, so a stock install draws a styled track as its author did.
struct AssSubtitleStyle: Equatable {
    var customize = false
    var sizeScale: Double = 1.0
    var verticalOffset: Double = 0
    var bold = false
    var textColor: Color = .white
    var backgroundColor: Color = .clear
    var outlineEnabled = true
    var outlineColor: Color = .black
    var outlineWidth = Double(SubtitleStyle.outlineWidthDefault)
    var fontId = SubtitleFonts.defaultId
    var backgroundRadius: Double = 0
    var shadowEnabled = false
    var shadowOpacity = Double(SubtitleStyle.shadowOpacityDefault)
    var shadowSize = Double(SubtitleStyle.shadowSizeDefault)

    static let sizeRange: ClosedRange<Double> = 0.5...2.0

    /// `applyAssSubtitleOverride`'s `sub-ass-override`.
    func mpvOverride(isAss: Bool) -> String {
        if !isAss { return "no" }
        if customize { return "force" }
        return abs(sizeScale - 1) > 0.001 ? "scale" : "no"
    }

    /// `sub-ass-style-overrides` Bold, only while the style is forced.
    func mpvBoldOverride(isAss: Bool) -> Bool? {
        mpvOverride(isAss: isAss) == "force" ? bold : nil
    }
}

/// The two subtitle settings both apps write under one key with different units, converted at
/// the settings blob so each app reads its own.
///
/// `subtitle_size` is a scale here (1.0) and a percentage there (100, clamped 50–200), so an
/// unconverted 100 from the Android app became a hundredfold scale here, and our 1.0 reached it as
/// 1%. `subtitle_vertical_offset` is a distance in dp here (−100…300, 0 at mpv's own margin) and
/// an abstract −20…50 there that their mpv surface turns into `sub-pos` and `sub-margin-y`
/// (`NuvioMpvSurfaceView.applyAssSubtitleOverride`): `n = (o + 20) / 70`,
/// `sub-pos = 103.4 − 31n`, `sub-margin-y = 60n` in a 720-high space. The conversion puts the line
/// at the same height of the picture on both, measured through mpv on each side.
enum UpstreamSubtitleUnits {
    static let sizePercentRange = 50...200
    static let offsetRange = -20...50

    static func sizePercent(fromScale scale: Double) -> Int {
        min(sizePercentRange.upperBound, max(sizePercentRange.lowerBound, Int((scale * 100).rounded())))
    }

    static func scale(fromSizePercent percent: Double) -> Double {
        min(Double(sizePercentRange.upperBound), max(Double(sizePercentRange.lowerBound), percent)) / 100
    }

    /// Their offset, as a fraction of the picture's height from the bottom edge.
    private static func heightFraction(upstreamOffset offset: Double) -> Double {
        let span = Double(offsetRange.upperBound - offsetRange.lowerBound)
        let n = (min(Double(offsetRange.upperBound), max(Double(offsetRange.lowerBound), offset)) - Double(offsetRange.lowerBound)) / span
        let subPos = 103.4 - n * (103.4 - 72.4)
        return (100 - subPos) / 100 + (n * 60) / 720
    }

    /// The dp offset that puts our line at the same height: ours sits `baseInset + offset` dp up a
    /// 540 dp picture.
    static func offsetPoints(fromUpstreamOffset offset: Double) -> Double {
        let points = heightFraction(upstreamOffset: offset) * 540 - SubtitlePlacement.baseInset
        return min(SubtitlePlacement.offsetRange.upperBound, max(SubtitlePlacement.offsetRange.lowerBound, points))
    }

    static func upstreamOffset(fromPoints points: Double) -> Int {
        let low = heightFraction(upstreamOffset: Double(offsetRange.lowerBound))
        let high = heightFraction(upstreamOffset: Double(offsetRange.upperBound))
        let fraction = (points + SubtitlePlacement.baseInset) / 540
        let n = (fraction - low) / (high - low)
        let offset = Double(offsetRange.lowerBound) + n * Double(offsetRange.upperBound - offsetRange.lowerBound)
        return min(offsetRange.upperBound, max(offsetRange.lowerBound, Int(offset.rounded())))
    }
}
