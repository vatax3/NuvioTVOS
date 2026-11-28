import SwiftUI

/// Port of upstream's `LayoutCardDepthSection` / `CardDepthStyleControls` (1.2.0-beta.4): the
/// switch, three preset rows, the fine-tune values, the surfaces and a reset to default.
///
/// Adaptation: upstream's fine-tune is a dialog with a poster preview beside three sliders. Here
/// the three values are steppers inline under the presets, over upstream's ranges (edge 0–70,
/// sheen 0–25, coverage 0–100, step 1), so the effect is judged on the posters behind the panel.
struct CardDepthSettingsSection: View {
    @Bindable var layout: LayoutSettingsStore

    /// `PresetOption`s, in upstream's percent.
    static let edgePresets = [28, 42, 56]
    static let sheenPresets = [0, 10, 16]
    static let coveragePresets = [0, 50, 100]

    private var edgeLabels: [String] {
        [L10n.text("settings.card_depth.edge_subtle", fallback: "Subtle"),
         L10n.text("settings.card_depth.edge_balanced", fallback: "Balanced"),
         L10n.text("settings.card_depth.edge_bold", fallback: "Bold")]
    }

    private var sheenLabels: [String] {
        [L10n.text("settings.card_depth.sheen_off", fallback: "Off"),
         L10n.text("settings.card_depth.sheen_soft", fallback: "Soft"),
         L10n.text("settings.card_depth.sheen_bright", fallback: "Bright")]
    }

    private var coverageLabels: [String] {
        [L10n.text("settings.card_depth.coverage_top", fallback: "Top only"),
         L10n.text("settings.card_depth.coverage_half", fallback: "Half"),
         L10n.text("settings.card_depth.coverage_full", fallback: "Full outline")]
    }

    var body: some View {
        SettingsCard(title: L10n.text("settings.card_depth.title", fallback: "Card Depth Effect")) {
            SettingsToggle(
                title: L10n.text("settings.card_depth.enabled", fallback: "Enable depth effect"),
                subtitle: L10n.text("settings.card_depth.description", fallback: "Adds a lit top edge and a soft sheen to image cards for a subtle sense of depth."),
                systemImage: "cube.transparent",
                isOn: $layout.cardDepthEnabled
            )
            if layout.cardDepthEnabled {
                presetRow(title: L10n.text("settings.card_depth.edge", fallback: "Edge glow"), presets: Self.edgePresets, labels: edgeLabels, value: percent(\.cardDepthEdgeStrength))
                presetRow(title: L10n.text("settings.card_depth.sheen", fallback: "Top sheen"), presets: Self.sheenPresets, labels: sheenLabels, value: percent(\.cardDepthSheenStrength))
                presetRow(title: L10n.text("settings.card_depth.edge_coverage", fallback: "Edge coverage"), presets: Self.coveragePresets, labels: coverageLabels, value: percent(\.cardDepthEdgeCoverage))
            }
        }

        if layout.cardDepthEnabled {
            SettingsCard(
                title: L10n.text("settings.card_depth.fine_tune", fallback: "Fine-tune"),
                footnote: L10n.text("settings.card_depth.fine_tune_hint", fallback: "Use left and right on your remote to adjust each value.")
            ) {
                stepper(L10n.text("settings.card_depth.edge_value", fallback: "Edge glow"), percent(\.cardDepthEdgeStrength), max: 70)
                stepper(L10n.text("settings.card_depth.sheen_value", fallback: "Sheen"), percent(\.cardDepthSheenStrength), max: 25)
                stepper(L10n.text("settings.card_depth.coverage_value", fallback: "Edge coverage"), percent(\.cardDepthEdgeCoverage), max: 100)
            }

            SettingsCard(title: L10n.text("settings.card_depth.apply_to", fallback: "Apply to")) {
                SettingsToggle(title: L10n.text("settings.card_depth.surface_posters", fallback: "Posters"), isOn: $layout.cardDepthPostersEnabled)
                SettingsToggle(title: L10n.text("settings.card_depth.surface_continue_watching", fallback: "Continue Watching"), isOn: $layout.cardDepthContinueWatchingEnabled)
                SettingsToggle(title: L10n.text("settings.card_depth.surface_episodes", fallback: "Episode cards"), isOn: $layout.cardDepthEpisodeCardsEnabled)
                SettingsToggle(title: L10n.text("settings.card_depth.surface_cast", fallback: "Cast"), isOn: $layout.cardDepthCastEnabled)
                SettingsToggle(title: L10n.text("settings.card_depth.surface_trailers", fallback: "Trailers"), isOn: $layout.cardDepthTrailersEnabled)
            }
        }

        SettingsCard {
            SettingsRow(
                title: L10n.text("settings.card_depth.reset", fallback: "Reset to Default"),
                systemImage: "arrow.counterclockwise",
                action: { layout.resetCardDepth() }
            )
        }
    }

    /// A 0…1 store value as upstream's whole percent.
    private func percent(_ keyPath: ReferenceWritableKeyPath<LayoutSettingsStore, Double>) -> Binding<Int> {
        Binding(
            get: { Int((layout[keyPath: keyPath] * 100).rounded()) },
            set: { layout[keyPath: keyPath] = Double($0) / 100 }
        )
    }

    /// `OptionRow`: a chip is selected only when the value is exactly its preset, so a fine-tuned
    /// value selects none.
    private func presetRow(title: String, presets: [Int], labels: [String], value: Binding<Int>) -> some View {
        SettingsChipSelectRow(
            title: title,
            chips: zip(presets, labels).map { (id: String($0), label: $1) },
            isSelected: { $0 == String(value.wrappedValue) },
            toggle: { if let chosen = Int($0) { value.wrappedValue = chosen } }
        )
    }

    private func stepper(_ title: String, _ value: Binding<Int>, max: Int) -> some View {
        SettingsStepperRow(title: title, value: value, range: 0...max, format: { "\($0)%" })
    }
}
