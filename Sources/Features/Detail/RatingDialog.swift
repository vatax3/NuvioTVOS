import SwiftUI

/// Target for `RatingDialog`: either a title (movie/show) or one of its episodes.
struct RatingDialogTarget: Identifiable, Hashable {
    var media: RatingMediaReference
    var title: String
    var subtitle: String?
    var provider: TrackingProviderId

    var id: String { "\(provider.rawValue):\(media.stableKey)" }
}

/// Compact pill button on the Details hero — port of upstream's `RatingActionButton`.
///
/// Renders as an icon-only circle when unrated and expands with the formatted score (`8`, `8.5`)
/// beside a filled star once rated, keeping the hero action row compact.
struct RatingActionButton: View {
    let rating: Double?
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: NuvioTheme.spacing.xs) {
                Image(systemName: rating != nil ? "star.fill" : "star")
                if let rating {
                    Text(ViewerRatings.format(rating))
                }
            }
            .nuvioText(NuvioTextStyles.button)
            .padding(.horizontal, rating != nil ? NuvioTheme.spacing.lg : 0)
            .frame(minWidth: NuvioTheme.components.buttonHeight)
            .frame(height: NuvioTheme.components.buttonHeight)
        }
        .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary, selected: rating != nil))
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let heading = L10n.text("rating.your_rating", fallback: "Your rating")
        if let rating {
            let formatted = L10n.format("rating.value", fallback: "%@ out of 10", ViewerRatings.format(rating))
            return "\(heading), \(formatted)"
        }
        return "\(heading), \(L10n.text("rating.rate", fallback: "Rate"))"
    }
}

/// Modal overlay for rating a title or episode — port of upstream's `RatingDialog`, `RatingPanel`,
/// and `RatingStars`.
///
/// Adapted to tvOS focus navigation: the five half-step stars sit inside a focusable control whose
/// `.onMoveCommand` steps left/right across 1...10 (each star = 2 points) and moves down to the
/// Save/Remove row, while pressing Select on the stars confirms when the value changed.
struct RatingDialog: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AppSettings.self) private var settings
    @Environment(ViewerRatingsStore.self) private var viewerRatings

    let target: RatingDialogTarget
    let onResult: (_ saved: Bool, _ removed: Bool, _ provider: TrackingProviderId) -> Void
    let onDismiss: () -> Void

    @State private var value: Int = 0
    @State private var isSaving = false

    private enum FocusTarget: Hashable {
        case stars
        case remove
        case save
    }
    @FocusState private var focus: FocusTarget?

    private var currentRating: Double? {
        viewerRatings.rating(for: target.media, provider: target.provider)
    }

    private var canSave: Bool {
        !isSaving && value > 0 && Double(value) != currentRating
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            VStack(spacing: NuvioTheme.spacing.lg) {
                VStack(spacing: NuvioTheme.spacing.xxs) {
                    Text(L10n.text("rating.your_rating", fallback: "Your rating"))
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.textSecondary)

                    Text(target.title)
                        .nuvioText(NuvioTypography.headlineLarge)
                        .foregroundStyle(colors.textPrimary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    if let subtitle = target.subtitle?.nilIfBlank {
                        Text(subtitle)
                            .nuvioText(NuvioTextStyles.bodyCompact)
                            .foregroundStyle(colors.textSecondary)
                            .lineLimit(1)
                    }
                }

                scoreReadout

                starsBar

                Text(L10n.format("rating.syncs_to", fallback: "Syncs to %@", target.provider.displayName))
                    .nuvioText(NuvioTextStyles.metadata)
                    .foregroundStyle(colors.textTertiary)
                    .multilineTextAlignment(.center)

                actionRow
            }
            .padding(NuvioTheme.spacing.xl)
            .frame(width: dp(540))
            .background(
                RoundedRectangle(cornerRadius: NuvioTheme.radii.xl, style: .continuous)
                    .fill(colors.backgroundElevated)
            )
        }
        .focusSection()
        .onExitCommand(perform: onDismiss)
        .onAppear {
            if let existing = currentRating {
                value = min(max(Int(existing.rounded()), 1), ViewerRatings.maxScore)
            } else {
                value = 0
            }
            focus = .stars
        }
    }

    private var scoreReadout: some View {
        HStack(alignment: .firstTextBaseline, spacing: NuvioTheme.spacing.xxs) {
            Text(value > 0 ? "\(value)" : "–")
                .font(.system(size: dp(56), weight: value > 0 ? .bold : .light, design: .rounded))
                .foregroundStyle(value > 0 ? colors.textPrimary : colors.textTertiary)
                .contentTransition(.numericText())
            Text("/\(ViewerRatings.maxScore)")
                .nuvioText(NuvioTextStyles.cardTitle)
                .foregroundStyle(colors.textTertiary)
        }
        .animation(NuvioMotion.focusTween, value: value)
    }

    private var starsBar: some View {
        Button(action: {
            if canSave { submit(value) }
        }) {
            HStack(spacing: dp(10)) {
                ForEach(0..<5, id: \.self) { index in
                    let fraction = min(max((Double(value) / 2.0) - Double(index), 0.0), 1.0)
                    halfStar(fraction: fraction)
                }
            }
            .padding(.horizontal, dp(22))
            .padding(.vertical, dp(14))
            .background(
                RoundedRectangle(cornerRadius: NuvioTheme.radii.xl, style: .continuous)
                    .fill(focus == .stars ? colors.secondary.opacity(0.16) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: NuvioTheme.radii.xl, style: .continuous)
                    .strokeBorder(
                        focus == .stars ? colors.focusRing : Color.clear,
                        lineWidth: dp(2.5)
                    )
            )
        }
        .buttonStyle(.plain)
        .focused($focus, equals: .stars)
        .onMoveCommand { direction in
            switch direction {
            case .left:
                value = max(1, value == 0 ? 1 : value - 1)
            case .right:
                value = min(ViewerRatings.maxScore, value + 1)
            case .down:
                focus = currentRating != nil ? .remove : (canSave ? .save : .stars)
            default:
                break
            }
        }
        .accessibilityLabel(L10n.text("rating.your_rating", fallback: "Your rating"))
        .accessibilityValue(L10n.format("rating.value", fallback: "%@ out of 10", "\(value)"))
    }

    private func halfStar(fraction: Double) -> some View {
        let size = dp(44)
        return ZStack {
            Image(systemName: "star.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(colors.textPrimary.opacity(0.14))

            Image(systemName: "star.fill")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(colors.secondary)
                .mask(alignment: .leading) {
                    Rectangle()
                        .frame(width: size * fraction)
                }
        }
        .frame(width: size, height: size)
        .animation(NuvioMotion.focusTween, value: fraction)
    }

    private var actionRow: some View {
        HStack(spacing: NuvioTheme.spacing.md) {
            if currentRating != nil {
                Button(action: { submit(nil) }) {
                    Text(L10n.text("rating.remove", fallback: "Remove"))
                        .nuvioText(NuvioTextStyles.button)
                        .frame(maxWidth: .infinity)
                        .frame(height: NuvioTheme.components.buttonHeight)
                }
                .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))
                .disabled(isSaving)
                .focused($focus, equals: .remove)
            }

            Button(action: { submit(value) }) {
                Text(L10n.text("rating.save", fallback: "Save"))
                    .nuvioText(NuvioTextStyles.button)
                    .frame(maxWidth: .infinity)
                    .frame(height: NuvioTheme.components.buttonHeight)
            }
            .buttonStyle(NuvioPillButtonStyle(emphasis: .primary))
            .disabled(!canSave)
            .focused($focus, equals: .save)
        }
    }

    private func submit(_ rating: Int?) {
        guard !isSaving else { return }
        isSaving = true
        Task {
            let saved = await viewerRatings.rate(media: target.media, rating: rating, settings: settings)
            isSaving = false
            onResult(saved, rating == nil, target.provider)
            onDismiss()
        }
    }
}
