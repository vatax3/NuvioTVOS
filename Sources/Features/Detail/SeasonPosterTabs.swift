import SwiftUI

/// The season tabs as posters — upstream's poster mode of `SeasonTabs` / `SeasonTab` /
/// `SeasonPosterImage` (`EpisodesSection.kt`, 1.2.0-beta.4), behind `detail_season_posters_enabled`.
/// A 2:3 poster 150 dp tall with 6 dp corners and the season's name under it; the selected
/// season keeps a faint outline while focus is elsewhere, and the poster takes the card depth
/// of the poster surface.
struct SeasonPosterTabs: View {
    @Environment(\.nuvioColors) private var colors

    let seasons: [Int]
    let posters: [Int: String?]
    let label: (Int) -> String
    @Binding var selection: Int

    static let height: CGFloat = dp(150)
    static let aspect: CGFloat = 2.0 / 3.0
    static let cornerRadius: CGFloat = dp(6)

    @FocusState private var focused: Int?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: NuvioTheme.spacing.lg) {
                ForEach(seasons, id: \.self) { season in
                    tab(season)
                }
            }
            .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
            .padding(.vertical, NuvioTheme.spacing.sm)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func tab(_ season: Int) -> some View {
        let isSelected = season == selection
        let rowHasFocus = focused != nil
        let isHighlighted = focused == season || (isSelected && !rowHasFocus)
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return VStack(spacing: NuvioTheme.spacing.sm) {
            Button { selection = season } label: {
                RemoteImage(url: posters[season] ?? nil, contentMode: .fill) {
                    PosterPlaceholder()
                }
                .frame(width: Self.height * Self.aspect, height: Self.height)
                .background(colors.backgroundCard)
                .clipShape(shape)
                .cardDepth(.poster, cornerRadius: Self.cornerRadius)
                .overlay {
                    if isSelected && !rowHasFocus {
                        shape.strokeBorder(colors.textPrimary.opacity(0.25), lineWidth: NuvioTheme.spacing.hairline)
                    }
                }
            }
            .buttonStyle(NuvioCardButtonStyle(cornerRadius: Self.cornerRadius, focusedScale: 1))
            .focused($focused, equals: season)

            Text(label(season))
                .nuvioText(NuvioTextStyles.metadata)
                .fontWeight(isHighlighted ? .semibold : .regular)
                .foregroundStyle(isHighlighted ? colors.textPrimary : colors.textSecondary)
                .lineLimit(1)
                .frame(width: Self.height * Self.aspect)
        }
    }
}
