import SwiftUI

// MARK: - Option picker

/// A labelled setting whose value is one of a small enum. tvOS has no good popup picker for
/// a remote, so the choices live inline as a focusable chip run — the same shape the Compose
/// settings screens use.
struct SettingsOptionRow<T: SettingsOption>: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    var subtitle: String?
    var systemImage: String?
    var options: [T] = Array(T.allCases)
    @Binding var selection: T

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
            HStack(spacing: NuvioTheme.spacing.lg) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: NuvioTheme.sizes.icons.md))
                        .foregroundStyle(colors.textSecondary)
                        .frame(width: NuvioTheme.sizes.icons.lg)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
                    Text(title)
                        .nuvioText(NuvioTextStyles.cardTitle)
                        .foregroundStyle(colors.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .nuvioText(NuvioTextStyles.metadata)
                            .foregroundStyle(colors.textSecondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    ForEach(options) { option in
                        NuvioChip(
                            label: option.displayName,
                            isSelected: option == selection,
                            action: { selection = option }
                        )
                    }
                }
                .padding(.vertical, NuvioTheme.spacing.xs)
            }
            .clippedHorizontalScroller()
        }
        .padding(.horizontal, NuvioTheme.spacing.lg)
        .padding(.vertical, NuvioTheme.spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

// MARK: - Multi-select

/// Multi-selection over an enum — powers the preferred/required/excluded lists.
struct SettingsMultiSelectRow<T: SettingsOption>: View {
    let title: String
    var subtitle: String?
    var options: [T] = Array(T.allCases)
    @Binding var selection: [T]

    var body: some View {
        SettingsChipSelectRow(
            title: title,
            subtitle: subtitle,
            chips: options.map { ($0.rawValue, $0.displayName) },
            isSelected: { raw in selection.contains { $0.rawValue == raw } },
            toggle: { raw in
                guard let option = options.first(where: { $0.rawValue == raw }) else { return }
                if let index = selection.firstIndex(of: option) {
                    selection.remove(at: index)
                } else {
                    selection.append(option)
                }
            }
        )
    }
}

/// The same row over plain names — installed addons, enabled plugins — where the choices are the
/// viewer's own rather than an enum's.
struct SettingsNameMultiSelectRow: View {
    let title: String
    var subtitle: String?
    let names: [String]
    @Binding var selection: [String]

    var body: some View {
        SettingsChipSelectRow(
            title: title,
            subtitle: subtitle,
            chips: names.map { ($0, $0) },
            isSelected: { selection.contains($0) },
            toggle: { name in
                if let index = selection.firstIndex(of: name) {
                    selection.remove(at: index)
                } else {
                    selection.append(name)
                }
            }
        )
    }
}

/// A title over a horizontal run of toggling chips.
struct SettingsChipSelectRow: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    var subtitle: String?
    let chips: [(id: String, label: String)]
    let isSelected: (String) -> Bool
    let toggle: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
                Text(title)
                    .nuvioText(NuvioTextStyles.cardTitle)
                    .foregroundStyle(colors.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.textSecondary)
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    ForEach(chips, id: \.id) { chip in
                        NuvioChip(
                            label: chip.label,
                            isSelected: isSelected(chip.id),
                            action: { toggle(chip.id) }
                        )
                    }
                }
                .padding(.vertical, NuvioTheme.spacing.xs)
            }
            .clippedHorizontalScroller()
        }
        .padding(.horizontal, NuvioTheme.spacing.lg)
        .padding(.vertical, NuvioTheme.spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

/// Reorderable preference list — position drives ranking in the stream sorter.
struct SettingsPriorityListRow<T: SettingsOption>: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    var subtitle: String?
    @Binding var order: [T]

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
                Text(title)
                    .nuvioText(NuvioTextStyles.cardTitle)
                    .foregroundStyle(colors.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.textSecondary)
                }
            }

            VStack(spacing: NuvioTheme.spacing.xs) {
                ForEach(Array(order.enumerated()), id: \.element) { index, option in
                    HStack(spacing: NuvioTheme.spacing.md) {
                        Text("\(index + 1)")
                            .nuvioText(NuvioTextStyles.metadata)
                            .foregroundStyle(colors.textTertiary)
                            .frame(width: dp(28), alignment: .leading)
                        Text(option.displayName)
                            .nuvioText(NuvioTextStyles.bodyCompact)
                            .foregroundStyle(colors.textPrimary)
                        Spacer(minLength: 0)
                        Button(action: { move(index, by: -1) }) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: NuvioTheme.sizes.icons.xs, weight: .semibold))
                                .frame(width: dp(40), height: dp(40))
                        }
                        .buttonStyle(NuvioRowButtonStyle(cornerRadius: NuvioTheme.radii.full))
                        .disabled(index == 0)
                        .opacity(index == 0 ? NuvioTheme.effects.disabledAlpha : 1)
                        .accessibilityLabel(L10n.format("accessibility.move_up", fallback: "Move %@ up", option.displayName))

                        Button(action: { move(index, by: 1) }) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: NuvioTheme.sizes.icons.xs, weight: .semibold))
                                .frame(width: dp(40), height: dp(40))
                        }
                        .buttonStyle(NuvioRowButtonStyle(cornerRadius: NuvioTheme.radii.full))
                        .disabled(index == order.count - 1)
                        .opacity(index == order.count - 1 ? NuvioTheme.effects.disabledAlpha : 1)
                        .accessibilityLabel(L10n.format("accessibility.move_down", fallback: "Move %@ down", option.displayName))
                    }
                    .foregroundStyle(colors.textSecondary)
                    .padding(.horizontal, NuvioTheme.spacing.md)
                    .padding(.vertical, NuvioTheme.spacing.xs)
                    .background {
                        RoundedRectangle(cornerRadius: NuvioTheme.radii.sm, style: .continuous)
                            .fill(colors.surface.opacity(0.5))
                    }
                }
            }
        }
        .padding(.horizontal, NuvioTheme.spacing.lg)
        .padding(.vertical, NuvioTheme.spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }

    private func move(_ index: Int, by offset: Int) {
        let target = index + offset
        guard order.indices.contains(target) else { return }
        order.swapAt(index, target)
    }
}

// MARK: - Numeric stepper

/// A `-`/value/`+` row.
///
/// **Not** wrapped in `SettingsRow`, and that is the whole point. It used to be, with the two
/// buttons handed in as the trailing accessory and `action: {}` on the row itself — and on tvOS
/// the contents of a `Button`'s label are not focusable, so neither step button could ever be
/// reached. Select hit the empty row action and did nothing; Left and Right skipped the row
/// entirely and moved to the next focus section. Reported as "unable to change + and - settings",
/// and it was true of **every** stepper in the app: poster width, height, corner radius, the
/// expansion delay, and the playback, debrid and tracking values built on the decimal variant.
struct SettingsStepperRow: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    var subtitle: String?
    var systemImage: String?
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step: Int = 1
    var format: (Int) -> String = { "\($0)" }
    /// Steps through these values instead of `range` — upstream's `SliderSettingsItem(values:)`,
    /// for a scale that is not evenly spaced.
    var values: [Int]? = nil

    var body: some View {
        SettingsRowContent(
            title: title,
            subtitle: subtitle,
            systemImage: systemImage,
            trailing: {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    stepButton(
                        "minus",
                        label: L10n.format("accessibility.decrease", fallback: "Decrease %@", title),
                        enabled: canStep(by: -1)
                    ) {
                        stepValue(by: -1)
                    }
                    Text(format(value))
                        .nuvioText(NuvioTextStyles.cardTitle)
                        .foregroundStyle(colors.textPrimary)
                        .frame(minWidth: dp(96))
                        .accessibilityIdentifier("settings.stepper.value.\(title)")
                    stepButton(
                        "plus",
                        label: L10n.format("accessibility.increase", fallback: "Increase %@", title),
                        enabled: canStep(by: 1)
                    ) {
                        stepValue(by: 1)
                    }
                }
            }
        )
        .focusSection()
    }

    private func canStep(by direction: Int) -> Bool {
        if let values, let index = values.firstIndex(of: value) {
            return values.indices.contains(index + direction)
        }
        return direction < 0 ? value > range.lowerBound : value < range.upperBound
    }

    private func stepValue(by direction: Int) {
        if let values, let index = values.firstIndex(of: value) {
            guard values.indices.contains(index + direction) else { return }
            value = values[index + direction]
            return
        }
        value = direction < 0
            ? max(range.lowerBound, value - step)
            : min(range.upperBound, value + step)
    }

    private func stepButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: NuvioTheme.sizes.icons.sm, weight: .semibold))
                .frame(width: dp(44), height: dp(44))
                .contentShape(Rectangle())
        }
        .buttonStyle(NuvioRowButtonStyle(cornerRadius: NuvioTheme.radii.full))
        .disabled(!enabled)
        .opacity(enabled ? 1 : NuvioTheme.effects.disabledAlpha)
        .accessibilityLabel(label)
        .accessibilityValue(format(value))
    }
}

/// Same control for fractional values (subtitle scale, audio gain).
struct SettingsDecimalStepperRow: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    var subtitle: String?
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double = 0.1
    var format: (Double) -> String = { String(format: "%.1f", $0) }

    var body: some View {
        SettingsRowContent(
            title: title,
            subtitle: subtitle,
            trailing: {
                HStack(spacing: NuvioTheme.spacing.sm) {
                    stepButton(
                        "minus",
                        label: L10n.format("accessibility.decrease", fallback: "Decrease %@", title),
                        enabled: value > range.lowerBound
                    ) {
                        value = max(range.lowerBound, value - step)
                    }
                    Text(format(value))
                        .nuvioText(NuvioTextStyles.cardTitle)
                        .foregroundStyle(colors.textPrimary)
                        .frame(minWidth: dp(96))
                        .accessibilityIdentifier("settings.stepper.value.\(title)")
                    stepButton(
                        "plus",
                        label: L10n.format("accessibility.increase", fallback: "Increase %@", title),
                        enabled: value < range.upperBound
                    ) {
                        value = min(range.upperBound, value + step)
                    }
                }
            }
        )
        .focusSection()
    }

    private func stepButton(_ symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: NuvioTheme.sizes.icons.sm, weight: .semibold))
                .frame(width: dp(44), height: dp(44))
                .contentShape(Rectangle())
        }
        .buttonStyle(NuvioRowButtonStyle(cornerRadius: NuvioTheme.radii.full))
        .disabled(!enabled)
        .opacity(enabled ? 1 : NuvioTheme.effects.disabledAlpha)
        .accessibilityLabel(label)
        .accessibilityValue(format(value))
    }
}

// MARK: - Text entry

/// Secure-ish text row for API keys. tvOS shows its own full-screen keyboard on focus.
struct SettingsTextFieldRow: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    var subtitle: String?
    var placeholder: String = ""
    var masked: Bool = false
    @Binding var text: String
    var trailingAction: (label: String, action: () -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
                Text(title)
                    .nuvioText(NuvioTextStyles.cardTitle)
                    .foregroundStyle(colors.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.textSecondary)
                }
            }

            HStack(spacing: NuvioTheme.spacing.md) {
                TextField(placeholder, text: $text)
                    .textFieldStyle(.plain)
                    .nuvioText(NuvioTextStyles.bodyCompact)
                    .padding(.horizontal, NuvioTheme.spacing.lg)
                    .padding(.vertical, NuvioTheme.spacing.md)
                    .background {
                        RoundedRectangle(cornerRadius: NuvioTheme.shapes.field, style: .continuous)
                            .fill(colors.field)
                    }

                if let trailingAction {
                    Button(action: trailingAction.action) {
                        Text(trailingAction.label)
                            .nuvioText(NuvioTextStyles.button)
                            .padding(.horizontal, NuvioTheme.spacing.xl)
                            .frame(height: NuvioTheme.components.buttonHeight)
                    }
                    .buttonStyle(NuvioPillButtonStyle(emphasis: .secondary))
                }
            }

            if masked, !text.isEmpty {
                Text("Saved · \(String(repeating: "•", count: min(text.count, 24)))")
                    .nuvioText(NuvioTypography.labelSmall)
                    .foregroundStyle(colors.textTertiary)
            }
        }
        .padding(.horizontal, NuvioTheme.spacing.lg)
        .padding(.vertical, NuvioTheme.spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
    }
}

// MARK: - Informational row

struct SettingsInfoRow: View {
    @Environment(\.nuvioColors) private var colors
    let title: String
    let value: String
    var tint: Color?

    var body: some View {
        HStack(spacing: NuvioTheme.spacing.lg) {
            Text(title)
                .nuvioText(NuvioTextStyles.bodyCompact)
                .foregroundStyle(colors.textSecondary)
            Spacer(minLength: 0)
            Text(value)
                .nuvioText(NuvioTextStyles.bodyCompact)
                .foregroundStyle(tint ?? colors.textPrimary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, NuvioTheme.spacing.lg)
        .padding(.vertical, NuvioTheme.spacing.sm)
        .accessibilityElement(children: .combine)
    }
}

/// A language preference, chosen from a list rather than typed.
///
/// The two-letter code is an implementation detail of the file format, not something a viewer
/// should have to know — and typing it wrong fails silently, which is the worst way for a
/// preference to be wrong. The catalogue is the same one the Android app offers, because these
/// values sync between the two.
struct SettingsLanguageRow: View {
    @Environment(\.nuvioColors) private var colors

    struct Choice: Identifiable, Hashable {
        let code: String
        let name: String
        var id: String { code }
    }

    let title: String
    var subtitle: String?
    var systemImage: String?
    /// Entries that are not languages — L10n.text("settings.common.none", fallback: "None"), L10n.text("settings.common.media_default", fallback: "Media default"), L10n.text("settings.common.device_language", fallback: "Device language").
    var specials: [Choice] = []
    @Binding var code: String

    @State private var isPickerPresented = false

    private var currentLabel: String {
        if let special = specials.first(where: { $0.code == code }) { return special.name }
        return MediaLanguage.named(code) ?? specials.first?.name ?? "—"
    }

    var body: some View {
        SettingsRow(
            title: title,
            subtitle: subtitle,
            systemImage: systemImage,
            trailing: {
                Text(currentLabel)
                    .nuvioText(NuvioTextStyles.bodyCompact)
                    .foregroundStyle(colors.secondary)
                    .lineLimit(1)
            },
            action: { isPickerPresented = true }
        )
        .fullScreenCover(isPresented: $isPickerPresented) {
            LanguagePickerView(title: title, specials: specials, code: $code) {
                isPickerPresented = false
            }
        }
    }
}

private struct LanguagePickerView: View {
    @Environment(\.nuvioColors) private var colors

    let title: String
    let specials: [SettingsLanguageRow.Choice]
    @Binding var code: String
    let onDismiss: () -> Void

    /// Seventy-odd entries do not fit a single column on a television, and a viewer scrolling
    /// one line at a time to reach Ukrainian is not a picker. Three columns puts the whole
    /// catalogue within a few presses in any direction.
    private let columns = 3

    private var rows: [[SettingsLanguageRow.Choice]] {
        let all = specials + MediaLanguage.all.map { .init(code: $0.code, name: $0.displayName) }
        return stride(from: 0, to: all.count, by: columns).map {
            Array(all[$0 ..< min($0 + columns, all.count)])
        }
    }

    var body: some View {
        ZStack {
            colors.background.ignoresSafeArea()

            VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
                Text(title)
                    .nuvioText(NuvioTextStyles.headline)
                    .foregroundStyle(colors.textPrimary)

                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: NuvioTheme.spacing.sm) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: NuvioTheme.spacing.sm) {
                                ForEach(row) { choice in
                                    LanguageChoiceCard(
                                        choice: choice,
                                        isSelected: choice.code == code,
                                        requestsInitialFocus: choice.code == code
                                    ) {
                                        code = choice.code
                                        onDismiss()
                                    }
                                }
                                if row.count < columns {
                                    ForEach(0 ..< (columns - row.count), id: \.self) { _ in
                                        Color.clear.frame(maxWidth: .infinity)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, NuvioTheme.spacing.sm)
                }
                .scrollClipDisabled()
            }
            .padding(.horizontal, NuvioTheme.layout.tvSafeHorizontal)
            .padding(.vertical, NuvioTheme.layout.tvSafeVertical)
        }
        .onExitCommand(perform: onDismiss)
    }
}

private struct LanguageChoiceCard: View {
    @Environment(\.nuvioColors) private var colors
    @FocusState private var focused: Bool

    let choice: SettingsLanguageRow.Choice
    let isSelected: Bool
    let requestsInitialFocus: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: NuvioTheme.spacing.sm) {
                Text(choice.name)
                    .nuvioText(NuvioTextStyles.cardTitle)
                    .foregroundStyle(isSelected ? colors.onSecondary : colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: NuvioTheme.sizes.icons.sm, weight: .semibold))
                        .foregroundStyle(colors.onSecondary)
                }
            }
            .padding(.horizontal, NuvioTheme.spacing.lg)
            .padding(.vertical, NuvioTheme.spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(NuvioRowButtonStyle(cornerRadius: NuvioTheme.radii.md, selected: isSelected))
        .background {
            RoundedRectangle(cornerRadius: NuvioTheme.radii.md, style: .continuous)
                .fill(isSelected ? colors.secondary : colors.backgroundCard)
        }
        .focused($focused)
        .onAppear {
            guard requestsInitialFocus else { return }
            Task { @MainActor in focused = true }
        }
    }
}
