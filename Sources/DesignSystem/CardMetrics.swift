import SwiftUI

// MARK: - Poster metrics
//
// Android exposes poster width/height/radius as user-tunable dp values in Layout settings, so
// the card components cannot read the static tokens. `PosterMetrics` carries the resolved
// values down through the environment; `NuvioComponents.posterCard` stays the default.

struct PosterMetrics: Equatable {
    var width: CGFloat
    var height: CGFloat
    var cornerRadius: CGFloat
    var showsLabels: Bool
    var preferLandscape: Bool
    var backdropExpandEnabled: Bool
    var backdropExpandDelay: Int
    /// `show_full_release_date`: card metadata shows the full date rather than the bare year.
    var showsFullReleaseDate: Bool = false
    /// `home_imdb_ratings_visibility`: whether a focused poster shows the title's score.
    var showsRatings: Bool = true
    /// `always_show_landscape_clearlogo`: on a landscape card, draw the title's logo over the
    /// artwork instead of its name underneath. Portrait cards are unaffected — a logo over a
    /// poster covers the art it is identifying, which is why upstream scopes this to landscape.
    var showsLandscapeLogo: Bool = false

    static let `default` = PosterMetrics(
        width: NuvioTheme.components.posterCard.width,
        height: NuvioTheme.components.posterCard.height,
        cornerRadius: NuvioTheme.components.posterCard.cornerRadius,
        showsLabels: true,
        preferLandscape: false,
        backdropExpandEnabled: true,
        backdropExpandDelay: 3
    )

    /// Landscape and square rails scale off the configured poster height so a viewer who
    /// shrinks their posters gets a proportionally shorter rail rather than a mixed one.
    func size(for shape: PosterShape) -> CGSize {
        switch shape {
        case .poster:
            return CGSize(width: width, height: height)
        case .landscape:
            let landscapeHeight = height * (dp(148) / dp(189))
            return CGSize(width: landscapeHeight * NuvioTheme.media.backdropAspectRatio, height: landscapeHeight)
        case .square:
            let side = height * (dp(170) / dp(189))
            return CGSize(width: side, height: side)
        }
    }

    /// The shape a rail item is actually drawn with, after the "landscape posters" override.
    func resolvedShape(for shape: PosterShape) -> PosterShape {
        preferLandscape && shape == .poster ? .landscape : shape
    }

    /// Grid columns that reflow with the poster size, so shrinking posters fits more per row
    /// instead of leaving the right edge empty.
    func gridColumns(
        spacing: CGFloat = NuvioTheme.components.row.itemSpacing,
        horizontalInset: CGFloat = NuvioTheme.components.row.horizontalPadding
    ) -> [GridItem] {
        let itemWidth = size(for: resolvedShape(for: .poster)).width
        let available = NuvioTheme.layout.screenWidth - horizontalInset * 2
        let count = max(2, Int((available + spacing) / (itemWidth + spacing)))
        return Array(repeating: GridItem(.fixed(itemWidth), spacing: spacing), count: count)
    }
}

private struct PosterMetricsKey: EnvironmentKey {
    static let defaultValue = PosterMetrics.default
}

extension EnvironmentValues {
    var posterMetrics: PosterMetrics {
        get { self[PosterMetricsKey.self] }
        set { self[PosterMetricsKey.self] = newValue }
    }
}

// MARK: - Card depth
//
// Port of upstream's `CardDepthStyle` and `CardDepthEffect.kt` (1.2.0-beta.4): a 1 dp white rim
// whose brightness falls from the top edge towards the bottom, and a white sheen over the top
// 22% of the card. Off by default, as upstream's is. Each surface (posters, continue watching,
// episodes, cast, trailers) opts in separately. Through 1.0.71 this was a renderer of our own
// (dark edges, a diagonal sheen) on the same synced keys, with other defaults, so the two apps
// drew different cards from one setting.

struct CardDepthStyle: Equatable {
    var enabled: Bool
    var posters: Bool
    var continueWatching: Bool
    var episodes: Bool
    var cast: Bool
    var trailers: Bool
    /// 0…1 here; upstream's 0…100 divided by 100 (`LayoutSettingsStore.depthFraction`).
    var edgeStrength: Double
    var edgeCoverage: Double
    var sheenStrength: Double

    /// `DEFAULT_CARD_DEPTH_EDGE_STRENGTH`, `_SHEEN_STRENGTH`, `_EDGE_COVERAGE`: 28, 10, 0.
    static let defaultEdgeStrength = 0.28
    static let defaultSheenStrength = 0.10
    static let defaultEdgeCoverage = 0.0

    static let `default` = CardDepthStyle(
        enabled: false,
        posters: true, continueWatching: true, episodes: true, cast: true, trailers: true,
        edgeStrength: defaultEdgeStrength, edgeCoverage: defaultEdgeCoverage, sheenStrength: defaultSheenStrength
    )

    enum Surface { case poster, continueWatching, episode, cast, trailer }

    /// `isEnabledFor`: the master switch and the surface's own.
    func isEnabled(_ surface: Surface) -> Bool {
        guard enabled else { return false }
        switch surface {
        case .poster: return posters
        case .continueWatching: return continueWatching
        case .episode: return episodes
        case .cast: return cast
        case .trailer: return trailers
        }
    }

    /// `cardDepthVisual`'s rim: full strength at the top, `0.33 + 0.67 × coverage` of it at the
    /// middle, `coverage` of it at the bottom.
    var rimAlphas: [Double] {
        let top = min(1, max(0, edgeStrength))
        let coverage = min(1, max(0, edgeCoverage))
        return [top, top * (0.33 + 0.67 * coverage), top * coverage]
    }

    /// The sheen's alpha at the top edge; it fades out over `sheenHeightFraction` of the height.
    var sheenAlpha: Double { min(1, max(0, sheenStrength)) }
    static let sheenHeightFraction = 0.22
}

private struct CardDepthStyleKey: EnvironmentKey {
    static let defaultValue = CardDepthStyle.default
}

extension EnvironmentValues {
    var cardDepth: CardDepthStyle {
        get { self[CardDepthStyleKey.self] }
        set { self[CardDepthStyleKey.self] = newValue }
    }
}

/// Draws the rim and sheen over artwork. Non-interactive, so it never affects focus.
struct CardDepthOverlay: View {
    @Environment(\.cardDepth) private var depth

    let surface: CardDepthStyle.Surface
    var cornerRadius: CGFloat
    /// `fallbackBorderAlpha`: a plain white rim drawn when depth is off for this surface. Only
    /// the episode cards ask for one (0.12 upstream).
    var fallbackBorderAlpha: Double = 0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if depth.isEnabled(surface) {
            let rim = depth.rimAlphas
            ZStack {
                if depth.sheenAlpha > 0 {
                    GeometryReader { proxy in
                        LinearGradient(
                            colors: [.white.opacity(depth.sheenAlpha), .clear],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: proxy.size.height * CardDepthStyle.sheenHeightFraction)
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                }
                if rim[0] > 0 {
                    shape.strokeBorder(
                        LinearGradient(colors: rim.map { Color.white.opacity($0) }, startPoint: .top, endPoint: .bottom),
                        lineWidth: dp(1)
                    )
                }
            }
            .clipShape(shape)
            .allowsHitTesting(false)
        } else if fallbackBorderAlpha > 0 {
            shape.strokeBorder(Color.white.opacity(fallbackBorderAlpha), lineWidth: dp(1))
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Applies the depth treatment for one card surface.
    func cardDepth(_ surface: CardDepthStyle.Surface, cornerRadius: CGFloat, fallbackBorderAlpha: Double = 0) -> some View {
        overlay { CardDepthOverlay(surface: surface, cornerRadius: cornerRadius, fallbackBorderAlpha: fallbackBorderAlpha) }
    }
}

// MARK: - Navigation feel
//
// `fast_horizontal_navigation_enabled` and `smooth_bring_into_view_enabled` govern how the
// rails respond to a held D-pad: the fast mode collapses the focus animation so a long press
// travels without lag, and smooth bring-into-view animates the scroll that follows focus.

struct NavigationFeel: Equatable {
    var fastHorizontal: Bool = true
    var smoothBringIntoView: Bool = true

    static let `default` = NavigationFeel()

    /// Focus ring / scale animation. Fast mode cuts it to roughly a frame so held navigation
    /// does not queue up animations behind the viewer.
    var focusAnimation: Animation {
        fastHorizontal
            ? .timingCurve(0.4, 0, 0.2, 1, duration: NuvioMotion.durations.quick / 2)
            : NuvioMotion.focusTween
    }

    /// Animation for the scroll that chases focus; `nil` means jump straight there.
    var scrollAnimation: Animation? {
        smoothBringIntoView ? NuvioMotion.focusTween : nil
    }
}

private struct NavigationFeelKey: EnvironmentKey {
    static let defaultValue = NavigationFeel.default
}

extension EnvironmentValues {
    var navigationFeel: NavigationFeel {
        get { self[NavigationFeelKey.self] }
        set { self[NavigationFeelKey.self] = newValue }
    }
}

// MARK: - Spoiler blur
//
// `blur_continue_watching_next_up` / `blur_unwatched_episodes`: artwork for something the
// viewer has not seen yet is blurred until the card takes focus.

struct SpoilerBlur: ViewModifier {
    let isActive: Bool
    let isRevealed: Bool

    func body(content: Content) -> some View {
        content
            .blur(radius: isActive && !isRevealed ? dp(9) : 0, opaque: true)
            .overlay {
                if isActive && !isRevealed {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: NuvioTheme.sizes.icons.md))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .animation(NuvioMotion.mediumTween, value: isRevealed)
    }
}

extension View {
    /// Blurs artwork that would spoil an unwatched episode, clearing while the card is focused.
    func spoilerBlur(active: Bool, revealed: Bool) -> some View {
        modifier(SpoilerBlur(isActive: active, isRevealed: revealed))
    }
}
