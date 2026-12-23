import SwiftUI

/// Nuvio-branded status layers above the system transport. They deliberately do not replace
/// `AVPlayerViewController`: Siri Remote scrubbing and the native track menus stay intact.
///
/// The source screen uses the same cover while auto-play is still choosing, as upstream's
/// `LoadingOverlay` serves both.
struct PlayerLoadingOverlay: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    let backdrop: String?
    let detail: String?

    init(title: String, backdrop: String?, detail: String?) {
        self.title = title
        self.backdrop = backdrop
        self.detail = detail
    }

    init(request: PlaybackRequest, showsDetail: Bool) {
        self.init(
            title: request.title,
            backdrop: request.backdrop ?? request.poster,
            detail: showsDetail ? L10n.text("player.preparing_stream") : nil
        )
    }

    var body: some View {
        ZStack {
            Color.black
            if let backdrop, let url = URL(string: backdrop) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.black
                }
                .opacity(0.42)
                .blur(radius: dp(5))
            }
            LinearGradient(
                colors: [.black.opacity(0.35), .black.opacity(0.9)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: NuvioTheme.spacing.lg) {
                ProgressView()
                    .controlSize(.large)
                    .tint(colors.secondary)
                Text(title)
                    .nuvioText(NuvioTextStyles.sectionTitle)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if let detail {
                    Text(detail)
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(.white.opacity(0.72))
                }
            }
            .padding(NuvioTheme.spacing.xl)
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Loading \(title)")
    }
}

/// Metadata shown on the pause screen — port of upstream's `PauseOverlay` inputs.
struct PlayerPauseMetadata: Equatable, Sendable {
    var logo: String?
    var year: String?
    var description: String?
    var cast: [MetaCastMember] = []
}

/// Port of upstream's `mergePauseCast` (`PauseOverlay.kt`, 7fa7fbfd5): directors, writers and
/// actors arrive in one list, so a person credited more than once gets one chip in first-seen
/// order with distinct roles joined by `" / "` and the first available photo kept.
enum PauseOverlayCast {
    static func merge(_ cast: [MetaCastMember]) -> [MetaCastMember] {
        var order: [String] = []
        var byKey: [String: MetaCastMember] = [:]
        for member in cast {
            let trimmedName = member.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }
            let key = member.tmdbId.map { "tmdb:\($0)" } ?? "name:\(trimmedName.lowercased())"
            guard var existing = byKey[key] else {
                order.append(key)
                byKey[key] = member
                continue
            }
            var roles: [String] = []
            var seenRoles = Set<String>()
            for raw in [existing.character, member.character].compactMap({ $0 }) {
                for part in raw.components(separatedBy: " / ") {
                    let clean = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty, seenRoles.insert(clean.lowercased()).inserted else { continue }
                    roles.append(clean)
                }
            }
            existing.character = roles.isEmpty ? nil : roles.joined(separator: " / ")
            existing.photo = existing.photo?.nilIfBlank ?? member.photo?.nilIfBlank
            byKey[key] = existing
        }
        return order.compactMap { byKey[$0] }
    }
}

struct PlayerPauseOverlay: View {
    @Environment(\.nuvioColors) private var colors

    let request: PlaybackRequest
    let showsClock: Bool
    var metadata: PlayerPauseMetadata = PlayerPauseMetadata()
    var onDismiss: () -> Void = {}

    @State private var logoFailed = false
    @State private var selectedCastMember: MetaCastMember?

    private var mergedCast: [MetaCastMember] {
        Array(PauseOverlayCast.merge(metadata.cast).prefix(8))
    }

    private var resolvedLogo: String? {
        metadata.logo?.nilIfBlank ?? request.logo?.nilIfBlank
    }

    private var yearAndEpisodeLine: String? {
        let year = metadata.year?.nilIfBlank ?? request.preview?.year.map(String.init)
        let episodeTag: String? = if let s = request.season, let e = request.episode {
            "S\(s)E\(e)"
        } else {
            nil
        }
        let parts = [year, episodeTag].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    .black.opacity(selectedCastMember != nil ? 0.72 : 0.28),
                    .black.opacity(0.86)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: NuvioTheme.spacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    if selectedCastMember == nil {
                        Text(L10n.text("player.you_are_watching"))
                            .nuvioText(NuvioTextStyles.metadata)
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    Spacer()
                    if showsClock {
                        TimelineView(.periodic(from: .now, by: 60)) { _ in
                            Text(Date(), style: .time)
                                .nuvioText(NuvioTextStyles.cardTitle)
                                .foregroundStyle(.white.opacity(0.92))
                        }
                    }
                }

                Spacer(minLength: 0)

                if let member = selectedCastMember {
                    PauseCastDetailView(member: member) {
                        withAnimation(NuvioMotion.quickTween) { selectedCastMember = nil }
                    }
                } else {
                    metadataContent
                }
            }
            .padding(.horizontal, NuvioTheme.layout.tvSafeHorizontal)
            .padding(.top, dp(48))
            .padding(.bottom, dp(104))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .focusSection()
        .onExitCommand {
            if selectedCastMember != nil {
                withAnimation(NuvioMotion.quickTween) { selectedCastMember = nil }
            } else {
                onDismiss()
            }
        }
    }

    private var metadataContent: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.md) {
            if let logo = resolvedLogo, !logoFailed {
                RemoteImage(url: logo, contentMode: .fit, onFailure: { logoFailed = true }) {
                    Color.clear
                }
                .frame(height: dp(96), alignment: .leading)
                .frame(minWidth: dp(100), maxWidth: dp(360), alignment: .leading)
                .accessibilityLabel(request.title)
                .accessibilityAddTraits(.isHeader)
            } else {
                Text(request.title)
                    .nuvioText(NuvioTextStyles.headline)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
            }

            if let metaLine = yearAndEpisodeLine {
                Text(metaLine)
                    .nuvioText(NuvioTextStyles.metadata)
                    .foregroundStyle(.white.opacity(0.75))
            }

            if let subtitle = request.subtitleLine?.nilIfBlank {
                Text(subtitle)
                    .nuvioText(NuvioTextStyles.cardTitle)
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(2)
            }

            if let description = metadata.description?.nilIfBlank {
                Text(description)
                    .nuvioText(NuvioTextStyles.bodyCompact)
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(3)
                    .frame(maxWidth: dp(980), alignment: .leading)
            }

            if !mergedCast.isEmpty {
                VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
                    Text(L10n.text("player.pause_cast", fallback: "Cast"))
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(.white.opacity(0.65))
                        .accessibilityAddTraits(.isHeader)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: NuvioTheme.spacing.md) {
                            ForEach(mergedCast) { member in
                                Button(action: {
                                    withAnimation(NuvioMotion.quickTween) { selectedCastMember = member }
                                }) {
                                    Text(member.name)
                                        .nuvioText(NuvioTextStyles.bodyCompact)
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                        .padding(.horizontal, dp(18))
                                        .padding(.vertical, dp(10))
                                }
                                .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))
                                .accessibilityLabel(
                                    member.character?.nilIfBlank.map { "\(member.name), \($0)" } ?? member.name
                                )
                            }
                        }
                        .padding(.vertical, dp(6))
                    }
                    .scrollClipDisabled()
                }
                .padding(.top, NuvioTheme.spacing.xs)
            }
        }
    }
}

private struct PauseCastDetailView: View {
    @Environment(\.nuvioColors) private var colors

    let member: MetaCastMember
    let onBack: () -> Void

    @FocusState private var backFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.xl) {
            Button(action: onBack) {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    Image(systemName: "chevron.backward")
                    Text(L10n.text("player.pause_back_to_details", fallback: "Back to details"))
                }
                .nuvioText(NuvioTextStyles.button)
                .padding(.horizontal, NuvioTheme.spacing.lg)
                .frame(height: NuvioTheme.components.buttonHeight)
            }
            .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))
            .focused($backFocused)

            HStack(alignment: .top, spacing: NuvioTheme.spacing.xl) {
                if let photo = member.photo?.nilIfBlank {
                    RemoteImage(url: photo, contentMode: .fill) {
                        colors.backgroundElevated
                    }
                    .frame(width: dp(160), height: dp(240))
                    .clipShape(RoundedRectangle(cornerRadius: NuvioTheme.radii.xl, style: .continuous))
                }

                VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
                    Text(member.name)
                        .nuvioText(NuvioTextStyles.headline)
                        .foregroundStyle(.white)
                        .lineLimit(2)

                    if let character = member.character?.nilIfBlank {
                        Text(L10n.format("player.pause_as_character", fallback: "as %@", character))
                            .nuvioText(NuvioTextStyles.cardTitle)
                            .foregroundStyle(.white.opacity(0.78))
                            .lineLimit(2)
                    }
                }
                .frame(maxWidth: dp(780), alignment: .leading)
            }
        }
        .onAppear { backFocused = true }
    }
}

struct ParentalGuideOverlay: View {
    @Environment(\.nuvioColors) private var colors

    let warnings: [ParentalWarning]

    var body: some View {
        if !warnings.isEmpty {
            // Match the Android/iOS guide: it is a brief, quiet annotation over playback, not
            // a dialog.  The old rounded card expanded visually into a large opaque black block
            // on tvOS and obscured the opening image.
            HStack(alignment: .top, spacing: NuvioTheme.spacing.sm) {
                Capsule()
                    .fill(colors.secondary)
                    .frame(width: dp(2), height: guideHeight)
                VStack(alignment: .leading, spacing: dp(2)) {
                    ForEach(Array(warnings.prefix(5)), id: \.self) { warning in
                        HStack(spacing: dp(4)) {
                            Text(warning.label)
                                .font(.system(size: sp(11), weight: .semibold))
                                .foregroundStyle(.white.opacity(0.88))
                            Text("·")
                                .font(.system(size: sp(11)))
                                .foregroundStyle(.white.opacity(0.40))
                            Text(warning.severity)
                                .font(.system(size: sp(11)))
                                .foregroundStyle(.white.opacity(0.58))
                        }
                        .frame(height: dp(18), alignment: .leading)
                    }
                }
            }
            .padding(.leading, NuvioTheme.layout.tvSafeHorizontal)
            .padding(.top, NuvioTheme.layout.tvSafeVertical)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .shadow(color: .black.opacity(0.80), radius: dp(5), y: dp(2))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(L10n.text("player.content_guide", fallback: "Content guide"))
        }
    }

    private var guideHeight: CGFloat {
        let visibleCount = min(warnings.count, 5)
        return CGFloat(visibleCount) * dp(18) + CGFloat(max(0, visibleCount - 1)) * dp(2)
    }
}
