import SwiftUI

/// Upstream's rewatch upgrade dialog (1.2.0-beta.4), shown when a free account picks a rewatch mode.
/// Theirs opens the Simkl plan page in a browser; tvOS has none, so the page is a QR code for a phone,
/// with its address beneath.
struct SimklRewatchUpgradeView: View {
    @Environment(\.nuvioColors) private var colors
    let onDismiss: () -> Void

    static let upgradeURL = "https://simkl.com/vip/"

    var body: some View {
        VStack(spacing: NuvioTheme.spacing.lg) {
            Text(L10n.text("settings.integrations.simkl_rewatch_pro_title", fallback: "Rewatch tracking requires Simkl PRO or VIP."))
                .nuvioText(NuvioTextStyles.cardTitle)
                .foregroundStyle(colors.textPrimary)
                .multilineTextAlignment(.center)
            Text(L10n.text(
                "settings.integrations.simkl_rewatch_pro_description",
                fallback: "Simkl records rewatches only for Pro or VIP accounts. Sessions already on your Simkl account stay there if your plan changes."
            ))
            .nuvioText(NuvioTextStyles.metadata)
            .foregroundStyle(colors.textSecondary)
            .multilineTextAlignment(.center)
            if let image = QRCodeRenderer.image(for: Self.upgradeURL) {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: dp(200), height: dp(200))
                    .padding(NuvioTheme.spacing.md)
                    .background {
                        RoundedRectangle(cornerRadius: NuvioTheme.radii.md, style: .continuous).fill(.white)
                    }
            }
            Text(L10n.format("settings.integrations.simkl_rewatch_pro_scan", fallback: "Upgrade from a phone: %@", Self.upgradeURL))
                .nuvioText(NuvioTextStyles.metadata)
                .foregroundStyle(colors.textSecondary)
            Button(action: onDismiss) {
                Text(L10n.text("settings.integrations.simkl_rewatch_pro_not_now", fallback: "Not now"))
                    .padding(.horizontal, NuvioTheme.spacing.xl)
                    .frame(height: NuvioTheme.components.buttonHeight)
            }
            .buttonStyle(NuvioPillButtonStyle(emphasis: .primary))
        }
        .frame(maxWidth: dp(640))
        .padding(NuvioTheme.spacing.xxxl)
    }
}
