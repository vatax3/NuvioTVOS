import SwiftUI

/// Files a title in the Nuvio library under a status: the *Library* group of upstream's list
/// chooser (`PosterListPickerDialog`, 1.2.0-beta.7 b0b3b9400), on its own here as Trakt's lists are.
///
/// The group is a single choice. Choosing another status moves the title there, choosing a title
/// not in the library adds it under that status, and choosing the status it already has takes it
/// out — upstream's `toggleTrackingMembershipSelection` within a selection group. Adaptation: each
/// press applies at once, as `TraktListPicker`'s do, where upstream collects them for a Save button;
/// with one choice per group there is nothing to collect.
struct LibraryStatusPicker: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(LibraryStore.self) private var library

    let preview: MetaPreview
    /// Adds the title under a status, with the side effects of an add from the poster menu.
    let onAdd: (LibraryStatus) -> Void
    /// Takes the title out, through the poster menu's own removal (and its Simkl warning).
    let onRemove: () -> Void
    let onDismiss: () -> Void

    @FocusState private var focused: LibraryStatus?

    /// `supportedContentTypes`: no "Watching" or "On Hold" for a film.
    static func statuses(for rawType: String) -> [LibraryStatus] {
        LibraryStatus.allCases.filter { $0.supports(rawType: rawType) }
    }

    private var current: LibraryStatus? {
        library.libraryItem(for: preview)?.effectiveStatus
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
                VStack(alignment: .leading, spacing: NuvioTheme.spacing.xxs) {
                    Text(L10n.text("library_status.title", fallback: "Library status"))
                        .nuvioText(NuvioTypography.headlineLarge)
                        .foregroundStyle(colors.textPrimary)
                    Text(preview.name)
                        .nuvioText(NuvioTextStyles.bodyCompact)
                        .foregroundStyle(colors.textSecondary)
                        .lineLimit(1)
                }

                VStack(alignment: .leading, spacing: NuvioTheme.spacing.xs) {
                    ForEach(Self.statuses(for: preview.rawType)) { status in
                        row(status)
                    }
                }
            }
            .padding(NuvioTheme.spacing.xl)
            .frame(width: dp(400), alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NuvioTheme.radii.xl, style: .continuous)
                    .fill(colors.backgroundElevated)
            )
        }
        .focusSection()
        .onExitCommand(perform: onDismiss)
        .onAppear { focused = current ?? Self.statuses(for: preview.rawType).first }
    }

    private func row(_ status: LibraryStatus) -> some View {
        let isCurrent = current == status
        return Button(action: { choose(status) }) {
            HStack(spacing: NuvioTheme.spacing.md) {
                Image(systemName: status.systemImage)
                    .frame(width: dp(22))
                Text(status.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isCurrent {
                    Image(systemName: "checkmark")
                }
            }
            .nuvioText(NuvioTextStyles.button)
            .foregroundStyle(colors.textPrimary)
            .padding(.horizontal, NuvioTheme.spacing.lg)
            .frame(height: NuvioTheme.components.buttonHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(NuvioRowButtonStyle(cornerRadius: NuvioTheme.radii.lg))
        .focused($focused, equals: status)
        .accessibilityIdentifier("libraryStatus.\(status.rawValue)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func choose(_ status: LibraryStatus) {
        if current == status {
            onRemove()
            return
        }
        if library.isInLibrary(preview) {
            library.setStatus(status, for: preview)
        } else {
            onAdd(status)
        }
        onDismiss()
    }
}
