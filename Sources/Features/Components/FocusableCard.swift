import SwiftUI

// MARK: - Card button style
//
// Android TV draws focus as a 2dp ring in the theme's focus colour plus a 1.02 scale and
// an 8dp elevation. tvOS's stock `.card` style instead applies Apple's parallax/lift, which
// reads nothing like Nuvio — so focus is rendered by hand here to match the Compose code.

struct NuvioCardButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.nuvioColors) private var colors
    @Environment(\.navigationFeel) private var feel

    var cornerRadius: CGFloat = NuvioTheme.components.posterCard.cornerRadius
    var focusedScale: CGFloat = NuvioTheme.components.posterCard.focusedScale
    var ringWidth: CGFloat = NuvioTheme.components.posterCard.focusedBorderWidth
    var showsRing: Bool = true
    var elevated: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if showsRing {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(isFocused ? colors.focusRing : .clear, lineWidth: ringWidth)
                }
            }
            .scaleEffect(scale(pressed: configuration.isPressed))
            .shadow(
                color: .black.opacity(elevated && isFocused ? 0.55 : 0),
                radius: isFocused ? NuvioTheme.elevations.focused : 0,
                y: isFocused ? NuvioTheme.elevations.card : 0
            )
            .animation(feel.focusAnimation, value: isFocused)
            .animation(NuvioMotion.quickTween, value: configuration.isPressed)
    }

    private func scale(pressed: Bool) -> CGFloat {
        if pressed { return NuvioMotion.pressedScale }
        return isFocused ? focusedScale : 1
    }
}

/// Focus treatment for list rows and settings entries: a filled focus background plus ring,
/// mirroring `SettingsDesignSystem`'s row styling rather than the poster card's scale.
struct NuvioRowButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.nuvioColors) private var colors

    var cornerRadius: CGFloat = NuvioTheme.radii.md
    var selected: Bool = false
    var scaleOnFocus: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(background)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isFocused ? colors.focusRing : .clear,
                        lineWidth: NuvioTheme.strokes.focus
                    )
            }
            .scaleEffect(scaleOnFocus && isFocused ? NuvioFocus.tokens.subtleScale : 1)
            .animation(NuvioMotion.focusTween, value: isFocused)
    }

    private var background: Color {
        if isFocused { return colors.focusBackground }
        if selected { return colors.focusBackground.opacity(0.55) }
        return .clear
    }
}

/// Pill/chip buttons — hero actions, filter chips, dialog actions.
struct NuvioPillButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused
    @Environment(\.nuvioColors) private var colors

    enum Emphasis { case primary, secondary, ghost }

    var emphasis: Emphasis = .secondary
    var selected: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foreground)
            .background {
                Capsule(style: .continuous).fill(background)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(borderColor, lineWidth: NuvioTheme.strokes.focus)
            }
            .scaleEffect(configuration.isPressed ? NuvioMotion.pressedScale : (isFocused ? NuvioMotion.focusScale : 1))
            .animation(NuvioMotion.focusTween, value: isFocused)
            .animation(NuvioMotion.quickTween, value: configuration.isPressed)
    }

    private var background: Color {
        switch emphasis {
        case .primary:
            return isFocused ? colors.focusRing : colors.secondary
        case .secondary:
            if isFocused { return colors.focusContent }
            return selected ? colors.focusBackground : colors.surfaceVariant.opacity(0.85)
        case .ghost:
            if isFocused { return colors.focusBackground }
            return selected ? colors.focusBackground.opacity(0.6) : .clear
        }
    }

    private var foreground: Color {
        switch emphasis {
        case .primary:
            return isFocused ? colors.textInverse : colors.onSecondary
        case .secondary:
            return isFocused ? colors.textInverse : colors.textPrimary
        case .ghost:
            return isFocused ? colors.focusContent : colors.textSecondary
        }
    }

    private var borderColor: Color {
        if isFocused { return colors.focusRing }
        if selected { return colors.secondaryVariant }
        return .clear
    }
}

// MARK: - Focus observation

/// Reports focus changes of the view it is applied to — used to drive hero backdrops, spoiler
/// blurs and marquee titles, which on Android come from `onFocusChanged`.
///
/// This used to read `\.isFocused` from the environment, and could not work. A `ViewModifier`
/// wraps its content, so the environment it reads is the **parent's** — the button being
/// modified is a descendant, and `isFocused` is published downwards into the focused view's own
/// subtree, never upwards to the modifier that sits outside it. The value was therefore whatever
/// the ancestor's was, which on Home is nothing at all.
///
/// `@FocusState` with `.focused()` is the supported way to ask "is *this* view focused", and the
/// focus engine writes to it directly. Every caller applies this to a `Button`, which is already
/// focusable, so the extra binding changes nothing about what can take focus.
///
/// Four features depended on this and none of them worked: the home hero following the cursor,
/// a poster expanding into its backdrop on focus, the spoiler blur lifting off an unwatched
/// episode still, and titles marqueeing. Confirmed by building both versions and screenshotting
/// the simulator — with the environment read, the focused card stays a flat poster.
struct FocusReporter: ViewModifier {
    @FocusState private var isFocused: Bool
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .onChange(of: isFocused, initial: true) { _, focused in
                onChange(focused)
            }
    }
}

extension View {
    func onFocusChange(_ action: @escaping (Bool) -> Void) -> some View {
        modifier(FocusReporter(onChange: action))
    }

    /// Binds focus only when the caller supplied a binding, so shared row components can be
    /// reused on screens that do not need to drive focus programmatically.
    @ViewBuilder
    func focusedIfAvailable(_ binding: FocusState<String?>.Binding?, equals value: String) -> some View {
        if let binding {
            focused(binding, equals: value)
        } else {
            self
        }
    }
}

// MARK: - Marquee text

/// Port of `FocusMarqueeText` — titles scroll horizontally only while focused.
struct FocusMarqueeText: View {
    let text: String
    var style: NuvioTextStyle = NuvioTextStyles.cardTitle
    var color: Color
    var isFocused: Bool

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var overflow: CGFloat { max(0, textWidth - containerWidth) }

    var body: some View {
        GeometryReader { proxy in
            Text(text)
                .nuvioText(style)
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .background {
                    GeometryReader { textProxy in
                        Color.clear
                            .onAppear { textWidth = textProxy.size.width }
                            .onChange(of: textProxy.size.width) { _, new in textWidth = new }
                    }
                }
                .offset(x: offset)
                .frame(width: proxy.size.width, alignment: .leading)
                .clipped()
                .onAppear { containerWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { _, new in containerWidth = new }
                .onChange(of: isFocused) { _, focused in animate(focused) }
        }
        .frame(height: sp(style.lineHeight))
    }

    private func animate(_ focused: Bool) {
        guard focused, overflow > 1 else {
            withAnimation(NuvioMotion.quickTween) { offset = 0 }
            return
        }
        // Pause at the start, scroll to the end, hold, then return — the Compose behaviour.
        let duration = Double(overflow) / dp(40)
        withAnimation(.easeInOut(duration: duration).delay(0.8).repeatForever(autoreverses: true)) {
            offset = -overflow
        }
    }
}

/// Multi-line text in a box of fixed height, which scrolls its remainder into view while focused.
///
/// The vertical counterpart of `FocusMarqueeText`, for an episode description clipped to a couple
/// of lines in a list. Port of upstream's `FocusScrollingText`, and the fixed height is the part
/// that matters rather than the scrolling: growing a focused row would push every row below it
/// while the focus engine is mid-gesture, and this codebase has already lost every catalog rail
/// once to a list whose heights moved under it. The box never changes size; only the text inside
/// it does.
struct FocusScrollingText: View {
    let text: String
    var style: NuvioTextStyle = NuvioTextStyles.metadata
    var color: Color
    var isFocused: Bool
    /// How many lines are visible at rest. Two is what the panel has room for.
    var lines: Int = 2

    @State private var textHeight: CGFloat = 0
    @State private var offset: CGFloat = 0

    private var boxHeight: CGFloat { sp(style.lineHeight) * CGFloat(lines) }
    private var overflow: CGFloat { max(0, textHeight - boxHeight) }

    var body: some View {
        Text(text)
            .nuvioText(style)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { textProxy in
                    Color.clear
                        .onAppear { textHeight = textProxy.size.height }
                        .onChange(of: textProxy.size.height) { _, new in textHeight = new }
                }
            }
            .offset(y: offset)
            .frame(height: boxHeight, alignment: .top)
            .clipped()
            .onChange(of: isFocused) { _, focused in animate(focused) }
            .onChange(of: text) { _, _ in offset = 0 }
    }

    private func animate(_ focused: Bool) {
        guard focused, overflow > 1 else {
            withAnimation(NuvioMotion.quickTween) { offset = 0 }
            return
        }
        // A long pause before anything moves: someone walking down the list should see still
        // text, and only someone who stopped on a row is asking to read the rest of it.
        let duration = Double(overflow) / dp(18)
        withAnimation(.easeInOut(duration: duration).delay(2.5).repeatForever(autoreverses: true)) {
            offset = -overflow
        }
    }
}

// MARK: - Section header

struct SectionHeader: View {
    @Environment(\.nuvioColors) private var colors
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
            Text(title)
                .nuvioText(NuvioTextStyles.sectionTitle)
                .foregroundStyle(colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .nuvioText(NuvioTextStyles.metadata)
                    .foregroundStyle(colors.textSecondary)
            }
        }
    }
}

// MARK: - Badges & chips

struct NuvioBadge: View {
    @Environment(\.nuvioColors) private var colors
    let text: String
    var tint: Color?
    var filled: Bool = false

    var body: some View {
        Text(text.uppercased())
            .nuvioText(NuvioTextStyles.badge)
            .foregroundStyle(filled ? colors.textInverse : (tint ?? colors.textSecondary))
            .padding(.horizontal, NuvioTheme.spacing.sm)
            .padding(.vertical, NuvioTheme.spacing.xxs)
            .background {
                RoundedRectangle(cornerRadius: NuvioTheme.shapes.badge, style: .continuous)
                    .fill(filled ? (tint ?? colors.secondary) : colors.surfaceVariant.opacity(0.7))
            }
            .overlay {
                RoundedRectangle(cornerRadius: NuvioTheme.shapes.badge, style: .continuous)
                    .strokeBorder((tint ?? colors.border).opacity(filled ? 0 : 0.5), lineWidth: NuvioTheme.strokes.hairline)
            }
    }
}

struct RatingLabel: View {
    @Environment(\.nuvioColors) private var colors
    let rating: Float

    var body: some View {
        HStack(spacing: NuvioTheme.spacing.xs) {
            Image(systemName: "star.fill")
                .font(.system(size: NuvioTheme.sizes.icons.xs))
                .foregroundStyle(colors.rating)
            Text(String(format: "%.1f", rating))
                .nuvioText(NuvioTextStyles.metadata)
                .foregroundStyle(colors.textPrimary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.format("rating.value", fallback: "%@ out of 10", String(format: "%.1f", rating)))
    }
}

/// The thin progress bar drawn under Continue Watching artwork.
struct WatchProgressBar: View {
    @Environment(\.nuvioColors) private var colors
    let fraction: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(colors.textPrimary.opacity(0.28))
                Capsule()
                    .fill(colors.secondary)
                    .frame(width: max(0, min(1, fraction)) * proxy.size.width)
            }
        }
        .frame(height: NuvioTheme.strokes.progress)
        .accessibilityHidden(true)
    }
}

// MARK: - Aggregated ratings (port of `MDBListRatingsRow`)

/// The viewer's enabled sources in their chosen order (`mdblist_rating_order`), on the detail
/// hero and — limited to three — on the Home hero. Adaptation: a coloured label per source where
/// upstream draws each source's logo.
struct RatingsStrip: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AppSettings.self) private var settings

    let ratings: MDBListRatings
    var maxItems: Int = .max

    var body: some View {
        HStack(spacing: NuvioTheme.spacing.lg) {
            ForEach(ratings.entries(order: settings.mdblist.enabledRatingOrder, maxItems: maxItems), id: \.provider) { entry in
                HStack(spacing: NuvioTheme.spacing.xs) {
                    Text(label(entry.provider))
                        .nuvioText(NuvioTypography.labelSmall)
                        .foregroundStyle(tint(entry.provider))
                    Text(MDBListRatingProvider.format(entry.provider, entry.value))
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.textPrimary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func label(_ provider: MDBListRatingProvider) -> String {
        switch provider {
        case .imdb: "IMDb"
        case .tmdb: "TMDB"
        case .tomatoes: "RT"
        case .audience: "Audience"
        case .metacritic: "Metacritic"
        case .trakt: "Trakt"
        case .letterboxd: "Letterboxd"
        case .mal: "MAL"
        }
    }

    private func tint(_ provider: MDBListRatingProvider) -> Color {
        switch provider {
        case .imdb: colors.sourceImdb
        case .tmdb: colors.sourceTmdb
        case .tomatoes: colors.error
        case .audience: colors.warning
        case .metacritic: colors.info
        case .trakt: colors.sourceTrakt
        case .letterboxd: colors.success
        case .mal: colors.sourceMdblist
        }
    }
}

extension View {
    /// Back on a top-level screen (#6). From anywhere below the screen's top control it returns
    /// there; on that control it is left unhandled, so the app leaves — the convention of the
    /// Apple TV and Netflix apps. A `nil` landing opts out. Focus in the sidebar is outside this
    /// subtree, so Back never reaches here from it and never touches the sidebar.
    func backReturnsToTop<Value: Hashable>(
        _ focus: FocusState<Value?>.Binding,
        landing: Value?
    ) -> some View {
        onExitCommand(perform: focus.wrappedValue != nil ? nil : landing.map { value in
            { focus.wrappedValue = value }
        })
    }
}

/// The focus value of a card in a rail. Home's rails share one `@FocusState`, and a title often
/// sits in two of them at once — started in Continue Watching and still in Popular. Keyed by the
/// title alone, both cards answered to one value: focus sent to one could land on the other, and
/// each rail's memory pulled it back, so focus stuck bouncing between the rails (#6). A scope per
/// rail keeps the values apart; `nil` leaves the key as it was, for screens with one rail per
/// binding.
enum RailFocusKey {
    static func make(_ scope: String?, _ key: String) -> String {
        scope.map { "\($0)#\(key)" } ?? key
    }
}

extension EnvironmentValues {
    /// Bumped by a screen that sends focus back to its top, so every rail forgets where it was
    /// left and the first one does not pull focus off its first card.
    @Entry var railFocusGeneration = 0
}

extension View {
    /// Where focus lands when the D-pad brings it into a rail from above or below: the card the
    /// rail was last left on, or its first card. Port of Android's `focusRestorer` on the home
    /// rows; tvOS on its own picks whichever card is geometrically nearest, which reads as random
    /// from one press to the next (#6).
    /// `preferred` replaces the first card for a rail not visited yet — the episode in progress.
    func railFocusMemory(
        _ focus: FocusState<String?>.Binding,
        keys: [String],
        preferred: String? = nil
    ) -> some View {
        modifier(RailFocusMemory(focus: focus, keys: keys, preferred: preferred))
    }
}

/// `defaultFocus(priority: .userInitiated)` reads as the tool for this and is not honoured when
/// focus crosses into a `focusSection` — checked in the simulator. So the rail watches focus
/// arrive and, when it came from outside, moves it on to the card it should have landed on.
private struct RailFocusMemory: ViewModifier {
    @Environment(\.railFocusGeneration) private var generation
    let focus: FocusState<String?>.Binding
    let keys: [String]
    let preferred: String?
    @State private var remembered: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: generation) { remembered = nil }
            .onChange(of: focus.wrappedValue) { old, new in
                guard let new, keys.contains(new) else { return }
                let enteredFromOutside = old.map { !keys.contains($0) } ?? true
                let target = [remembered, preferred].lazy
                    .compactMap { $0 }.first(where: keys.contains) ?? keys.first
                if enteredFromOutside, let target, target != new {
                    focus.wrappedValue = target
                    remembered = target
                } else {
                    remembered = new
                }
            }
    }
}
