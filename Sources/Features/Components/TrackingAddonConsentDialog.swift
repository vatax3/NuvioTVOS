import SwiftUI

/// Upstream's `TrackingAddonConsentDialog` (1.2.0-beta.5): what a tracking addon will receive, a box
/// to tick, and Install, which does nothing until the box is ticked. The box takes the focus first,
/// as theirs does, and Menu cancels.
struct TrackingAddonConsentDialog: View {
    @Environment(\.nuvioColors) private var colors

    let addonName: String
    let onInstall: () -> Void
    let onDismiss: () -> Void

    @State private var accepted = false
    @FocusState private var focused: Control?

    private enum Control: Hashable { case checkbox, cancel, install }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()

            VStack(spacing: NuvioTheme.spacing.lg) {
                ScrollView {
                    VStack(spacing: NuvioTheme.spacing.lg) {
                        Text(L10n.text("addon_tracking_consent.title", fallback: "Tracking addon"))
                            .nuvioText(NuvioTypography.headlineLarge)
                            .foregroundStyle(colors.textPrimary)
                            .multilineTextAlignment(.center)

                        Text(L10n.format(
                            "addon_tracking_consent.body",
                            fallback: "%@ is a tracking addon. Nuvio will send it your activity: what you play, pause and stop with the playback position, what you add to or remove from your library, and what you mark as watched or unwatched. This data leaves Nuvio and is handled by the addon's developer and the service it connects to.",
                            addonName
                        ))
                        .nuvioText(NuvioTextStyles.bodyCompact)
                        .foregroundStyle(colors.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        checkbox
                    }
                    .padding(NuvioTheme.spacing.xs)
                }
                .scrollClipDisabled()

                HStack(spacing: NuvioTheme.spacing.lg) {
                    Button(action: onDismiss) {
                        Text(L10n.text("addon_tracking_consent.cancel", fallback: "Cancel"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, NuvioTheme.spacing.sm)
                    }
                    .buttonStyle(NuvioPillButtonStyle())
                    .focused($focused, equals: .cancel)

                    Button(action: { if accepted { onInstall() } }) {
                        Text(L10n.text("addon_tracking_consent.install", fallback: "Install"))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, NuvioTheme.spacing.sm)
                            .opacity(accepted ? 1 : 0.45)
                    }
                    .buttonStyle(NuvioPillButtonStyle(emphasis: accepted ? .primary : .secondary))
                    .focused($focused, equals: .install)
                    .accessibilityIdentifier("addon_tracking_consent.install")
                }
                .nuvioText(NuvioTextStyles.button)
            }
            .padding(NuvioTheme.spacing.xl)
            .frame(width: dp(560))
            .frame(maxHeight: dp(560))
            .background(
                RoundedRectangle(cornerRadius: NuvioTheme.radii.xl, style: .continuous)
                    .fill(colors.backgroundElevated)
            )
        }
        .focusSection()
        .onExitCommand(perform: onDismiss)
        .onAppear { focused = .checkbox }
    }

    private var checkbox: some View {
        Button(action: { accepted.toggle() }) {
            HStack(spacing: NuvioTheme.spacing.md) {
                Image(systemName: accepted ? "checkmark.square.fill" : "square")
                    .foregroundStyle(accepted ? colors.secondary : colors.textSecondary)
                Text(L10n.text(
                    "addon_tracking_consent.checkbox",
                    fallback: "I agree to share my watch activity and library with this addon"
                ))
                .foregroundStyle(colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .nuvioText(NuvioTextStyles.bodyCompact)
            .padding(.horizontal, NuvioTheme.spacing.lg)
            .padding(.vertical, NuvioTheme.spacing.md)
            .contentShape(Rectangle())
        }
        .buttonStyle(NuvioRowButtonStyle(cornerRadius: NuvioTheme.radii.md))
        .focused($focused, equals: .checkbox)
        .accessibilityValue(accepted
            ? L10n.text("addon_tracking_consent.checked", fallback: "Checked")
            : L10n.text("addon_tracking_consent.unchecked", fallback: "Not checked"))
        .accessibilityIdentifier("addon_tracking_consent.checkbox")
    }
}

extension View {
    /// Hosts the consent question for one install screen.
    func trackingAddonConsent(_ consent: TrackingAddonConsent) -> some View {
        fullScreenCover(item: Binding(
            get: { consent.pending },
            set: { if $0 == nil, consent.pending != nil { consent.dismiss() } }
        )) { pending in
            TrackingAddonConsentDialog(
                addonName: pending.addon.displayName.nilIfBlank ?? pending.addon.baseUrl,
                onInstall: consent.install,
                onDismiss: consent.dismiss
            )
        }
    }
}
