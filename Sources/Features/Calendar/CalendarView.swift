import SwiftUI

/// The episode calendar, upstream's `CalendarScreen` (1.2.0-beta.5): what airs for the series the
/// viewer follows, as a month grid or as an agenda, opened from the sidebar.
///
/// Adaptations: the day panel sits under the month grid rather than sliding in from the side, so
/// focus moves into it with Down instead of a second focus layer; and the agenda is one row per
/// day rather than a single column, the shape every other rail in the app has.
struct CalendarView: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(AddonStore.self) private var addons
    @Environment(SimklAccountStore.self) private var simkl
    @Environment(NuvioAccountStore.self) private var account
    @Environment(ProfileStore.self) private var profiles
    @Environment(CalendarStore.self) private var calendar

    @State private var shownMonth: DateComponents = CalendarDays.day(of: Date())
    @State private var selectedDayKey: String?
    @FocusState private var focusedMode: CalendarViewMode?

    private var today: DateComponents { CalendarDays.day(of: Date()) }

    private var targets: [CalendarTarget] {
        CalendarSources.targets(library: library, simkl: simkl, calendar: calendar)
    }

    /// Upstream's window: the month before this one, to 120 days ahead.
    private var allDays: [CalendarDays.Day] {
        let cal = CalendarDays.calendar()
        let now = Date()
        let start = cal.date(byAdding: .month, value: -1, to: cal.date(from: DateComponents(year: today.year, month: today.month, day: 1)) ?? now) ?? now
        let end = cal.date(byAdding: .day, value: CalendarDays.futureDays, to: now) ?? now
        return CalendarDays.build(
            series: calendar.series(for: targets), now: now,
            from: CalendarDays.day(of: start), to: CalendarDays.day(of: end)
        )
    }

    private var agendaDays: [CalendarDays.Day] {
        let cal = CalendarDays.calendar()
        let start = CalendarDays.day(of: cal.date(byAdding: .day, value: -CalendarDays.pastDays, to: Date()) ?? Date())
        return allDays.filter { CalendarDays.key($0.date) >= CalendarDays.key(start) }
    }

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: NuvioTheme.spacing.xl) {
                    header
                    let days = allDays
                    if days.isEmpty {
                        emptyState
                    } else if settings.layout.calendarViewMode == .month {
                        monthView(days)
                    } else {
                        agendaView(scroller: scroller)
                    }
                }
                .padding(.top, NuvioTheme.layout.tvSafeVertical)
                .padding(.bottom, NuvioTheme.spacing.rail.tailPadding)
            }
            .scrollClipDisabled()
        }
        .background(colors.background)
        .task(id: calendar.scopeKey) { refresh() }
        .task { calendar.activate(CalendarSources.scope(account: account, profiles: profiles)); refresh() }
    }

    private func refresh() {
        calendar.refresh { [library, simkl, calendar, addons, account, profiles] in
            CalendarSources.context(
                library: library, simkl: simkl, calendar: calendar,
                addons: addons, account: account, profiles: profiles
            )
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: NuvioTheme.spacing.lg) {
            Text(L10n.text("navigation.calendar"))
                .nuvioText(NuvioTextStyles.display)
                .foregroundStyle(colors.textPrimary)
            if calendar.isRefreshing {
                ProgressView()
            }
            Spacer(minLength: 0)
            ForEach(CalendarViewMode.allCases, id: \.self) { mode in
                NuvioChip(
                    label: mode == .month
                        ? L10n.text("calendar.month", fallback: "Month")
                        : L10n.text("calendar.agenda", fallback: "Agenda"),
                    isSelected: settings.layout.calendarViewMode == mode,
                    action: { settings.layout.calendarViewMode = mode }
                )
                .focused($focusedMode, equals: mode)
            }
        }
        .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
    }

    @ViewBuilder
    private var emptyState: some View {
        let loading = calendar.isRefreshing || calendar.completedRefreshes == 0
        Text(loading
             ? L10n.text("calendar.loading", fallback: "Looking up the series you follow…")
             : L10n.text("calendar.empty", fallback: "Nothing is airing for the series you follow. Add series to your library or start watching one to see its episodes here."))
            .nuvioText(NuvioTextStyles.body)
            .foregroundStyle(colors.textSecondary)
            .frame(maxWidth: dp(900), alignment: .leading)
            .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
    }

    // MARK: Month

    private func monthView(_ days: [CalendarDays.Day]) -> some View {
        let byKey = Dictionary(days.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let year = shownMonth.year ?? today.year ?? 2026
        let month = shownMonth.month ?? today.month ?? 1
        let cells = CalendarDays.monthGrid(year: year, month: month, today: today, days: byKey)
        let firstAllowed = monthIndex(today) - 1
        let lastAllowed = max(monthIndex(today) + 1, days.last.map { monthIndex($0.date) } ?? 0)
        let selected = selectedDayKey.flatMap { byKey[$0] }
        return VStack(alignment: .leading, spacing: NuvioTheme.spacing.lg) {
            HStack(spacing: NuvioTheme.spacing.lg) {
                NuvioChip(label: "‹", action: { shift(by: -1) })
                    .disabled(monthIndex(shownMonth) <= firstAllowed)
                Text(monthTitle(year: year, month: month))
                    .nuvioText(NuvioTextStyles.sectionTitle)
                    .foregroundStyle(colors.textPrimary)
                    .frame(minWidth: dp(320))
                NuvioChip(label: "›", action: { shift(by: 1) })
                    .disabled(monthIndex(shownMonth) >= lastAllowed)
            }
            .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: NuvioTheme.spacing.sm), count: 7),
                      spacing: NuvioTheme.spacing.sm) {
                ForEach(weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.textSecondary)
                }
                ForEach(cells) { cell in
                    CalendarMonthCellView(cell: cell, isSelected: cell.id == selectedDayKey) {
                        selectedDayKey = cell.day == nil ? nil : cell.id
                    }
                }
            }
            .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
            .focusSection()

            if let selected {
                dayRow(selected)
            }
        }
    }

    private var weekdaySymbols: [String] {
        let cal = CalendarDays.calendar()
        let symbols = cal.shortWeekdaySymbols
        let first = cal.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    private func monthIndex(_ date: DateComponents) -> Int { (date.year ?? 0) * 12 + (date.month ?? 1) - 1 }

    private func shift(by months: Int) {
        let index = monthIndex(shownMonth) + months
        shownMonth = DateComponents(year: index / 12, month: index % 12 + 1, day: 1)
        selectedDayKey = nil
    }

    private func monthTitle(year: Int, month: Int) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMM yyyy")
        return formatter.string(from: CalendarDays.date(DateComponents(year: year, month: month, day: 1)))
    }

    // MARK: Agenda

    private func agendaView(scroller: ScrollViewProxy) -> some View {
        let days = agendaDays
        let focus = days.indices.contains(CalendarDays.focusIndex(days, today: today))
            ? days[CalendarDays.focusIndex(days, today: today)].id : nil
        return LazyVStack(alignment: .leading, spacing: NuvioTheme.spacing.xl) {
            ForEach(days) { day in
                dayRow(day).id(day.id)
            }
        }
        .onAppear {
            // Opens on today, or the next day with an episode, as upstream's agenda does.
            if let focus { scroller.scrollTo(focus, anchor: .top) }
        }
    }

    private func dayRow(_ day: CalendarDays.Day) -> some View {
        VStack(alignment: .leading, spacing: NuvioTheme.spacing.md) {
            HStack(spacing: NuvioTheme.spacing.md) {
                Text(dayTitle(day.date))
                    .nuvioText(NuvioTextStyles.sectionTitle)
                    .foregroundStyle(colors.textPrimary)
                if CalendarDays.key(day.date) == CalendarDays.key(today) {
                    Text(L10n.text("calendar.today", fallback: "Today"))
                        .nuvioText(NuvioTextStyles.metadata)
                        .foregroundStyle(colors.secondary)
                }
            }
            .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: NuvioTheme.components.row.itemSpacing) {
                    ForEach(day.items) { item in
                        CalendarEpisodeCard(item: item)
                    }
                }
                .padding(.horizontal, NuvioTheme.components.row.horizontalPadding)
                .padding(.vertical, NuvioTheme.spacing.sm)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }

    private func dayTitle(_ day: DateComponents) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEE d MMMM")
        return formatter.string(from: CalendarDays.date(day))
    }
}

/// One day of the month grid: its number, the posters of up to three series airing, and how many more.
private struct CalendarMonthCellView: View {
    @Environment(\.nuvioColors) private var colors
    let cell: CalendarDays.MonthCell
    let isSelected: Bool
    let action: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.xs) {
                HStack {
                    Text("\(cell.date.day ?? 0)")
                        .nuvioText(NuvioTextStyles.cardTitle)
                        .foregroundStyle(cell.isToday ? colors.secondary : (cell.inMonth ? colors.textPrimary : colors.textSecondary.opacity(0.5)))
                    Spacer(minLength: 0)
                    if cell.overflow > 0 {
                        Text("+\(cell.overflow)")
                            .nuvioText(NuvioTextStyles.metadata)
                            .foregroundStyle(colors.textSecondary)
                    }
                }
                HStack(spacing: dp(4)) {
                    ForEach(Array(cell.artwork.enumerated()), id: \.offset) { _, poster in
                        RemoteImage(url: poster, contentMode: .fill) { colors.backgroundCard }
                            .frame(width: dp(34), height: dp(50))
                            .clipShape(RoundedRectangle(cornerRadius: dp(4)))
                    }
                }
                .frame(height: dp(50), alignment: .leading)
            }
            .padding(NuvioTheme.spacing.sm)
            .frame(maxWidth: .infinity, minHeight: dp(96), alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: dp(10))
                    .fill(isFocused || isSelected ? colors.backgroundCard.opacity(1) : colors.backgroundCard.opacity(cell.inMonth ? 0.55 : 0.2))
            )
            .overlay(
                RoundedRectangle(cornerRadius: dp(10))
                    .stroke(cell.isToday ? colors.secondary : (isFocused ? colors.textPrimary.opacity(0.8) : .clear), lineWidth: dp(2))
            )
            .scaleEffect(isFocused ? 1.04 : 1)
            .animation(NuvioMotion.quickTween, value: isFocused)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
    }
}

/// An episode in the calendar: its still or the series artwork, blurred while unwatched when the
/// viewer blurs Continue Watching's next-up stills, and opening the series.
struct CalendarEpisodeCard: View {
    @Environment(\.nuvioColors) private var colors
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(Router.self) private var router
    let item: CalendarDays.Item
    @FocusState private var isFocused: Bool

    private var isWatched: Bool { library.isWatched(videoId: item.episode.videoId, threshold: settings.watchedThreshold) }

    /// The still when the viewer uses episode stills on Continue Watching, as upstream's calendar
    /// follows that setting (b5fda2f0).
    private var artwork: String? {
        if settings.layout.useEpisodeThumbnailsInContinueWatching, let still = item.episode.thumbnail { return still }
        return item.series.background ?? item.series.poster
    }

    /// Only an unwatched episode's own still is blurred (924b44cd).
    private var blurs: Bool {
        settings.layout.blurContinueWatchingNextUp && !isWatched
            && artwork == item.episode.thumbnail && item.episode.thumbnail != nil
    }

    private var badge: String? {
        if item.isPremiere { return L10n.text("calendar.premiere", fallback: "Premiere") }
        if item.isNewSeason { return L10n.text("calendar.new_season", fallback: "New season") }
        return nil
    }

    private var timeLabel: String {
        let formatter = DateFormatter()
        // A plain date has no time of day worth showing.
        if item.episode.released.count == 10 {
            return item.hasAired ? L10n.text("calendar.aired", fallback: "Aired") : L10n.text("calendar.airs", fallback: "Airs")
        }
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: item.releasedAt)
    }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: NuvioTheme.spacing.sm) {
                ZStack(alignment: .topLeading) {
                    RemoteImage(url: artwork, contentMode: .fill) { colors.backgroundCard }
                        .frame(width: dp(320), height: dp(180))
                        .clipped()
                        .spoilerBlur(active: blurs, revealed: isFocused)
                    HStack(spacing: NuvioTheme.spacing.xs) {
                        if let badge {
                            Text(badge.uppercased())
                                .nuvioText(NuvioTextStyles.metadata)
                                .fontWeight(.semibold)
                                .foregroundStyle(.white)
                                .padding(.horizontal, NuvioTheme.spacing.sm)
                                .padding(.vertical, dp(3))
                                .background(Capsule().fill(colors.secondary))
                        }
                        if isWatched {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.white)
                        }
                    }
                    .padding(NuvioTheme.spacing.sm)
                }
                .clipShape(RoundedRectangle(cornerRadius: dp(12)))
                .overlay(RoundedRectangle(cornerRadius: dp(12)).stroke(isFocused ? colors.textPrimary : .clear, lineWidth: dp(3)))

                Text(item.series.name)
                    .nuvioText(NuvioTextStyles.cardTitle)
                    .foregroundStyle(colors.textPrimary)
                    .lineLimit(1)
                Text([String(format: "S%02dE%02d", item.episode.season, item.episode.episode), item.episode.title]
                        .compactMap { $0 }.joined(separator: " · "))
                    .nuvioText(NuvioTextStyles.metadata)
                    .foregroundStyle(colors.textSecondary)
                    .lineLimit(1)
                Text(timeLabel)
                    .nuvioText(NuvioTextStyles.metadata)
                    .foregroundStyle(colors.textSecondary)
            }
            .frame(width: dp(320), alignment: .leading)
            .scaleEffect(isFocused ? 1.04 : 1)
            .animation(NuvioMotion.quickTween, value: isFocused)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
    }

    private func open() {
        let preview = library.cachedPreview(contentType: item.series.contentType, contentId: item.series.contentId)
            ?? MetaPreview(
                id: item.series.contentId, type: .series, rawType: item.series.contentType, name: item.series.name,
                poster: item.series.poster, background: item.series.background, logo: item.series.logo
            )
        router.openDetail(preview)
    }
}
