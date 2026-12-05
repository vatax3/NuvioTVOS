import Foundation

/// Upstream's `CalendarDays` (1.2.0-beta.5): followed series' episodes grouped by the day they
/// air in the viewer's zone, and the month grid built from those days.
enum CalendarDays {
    static let pastDays = 7
    static let futureDays = 120
    static let gridCells = 42
    static let cellArtwork = 3

    struct Item: Hashable, Identifiable {
        var series: CalendarSeries
        var episode: CalendarEpisode
        var releasedAt: Date
        var hasAired: Bool
        /// S01E01.
        var isPremiere: Bool { episode.season == 1 && episode.episode == 1 }
        /// The first episode of a season after the first (d5291511).
        var isNewSeason: Bool { episode.episode == 1 && episode.season > 1 }
        var id: String { "\(series.contentId)|\(episode.videoId)" }
    }

    struct Day: Hashable, Identifiable {
        var date: DateComponents
        var items: [Item]
        var id: String { CalendarDays.key(date) }
    }

    struct MonthCell: Hashable, Identifiable {
        var date: DateComponents
        var inMonth: Bool
        var isToday: Bool
        var day: Day?
        var artwork: [String?]
        var overflow: Int
        var id: String { CalendarDays.key(date) }
    }

    static func key(_ date: DateComponents) -> String {
        String(format: "%04d-%02d-%02d", date.year ?? 0, date.month ?? 0, date.day ?? 0)
    }

    static func calendar(zone: TimeZone = .current) -> Calendar {
        var calendar = Calendar.current
        calendar.timeZone = zone
        return calendar
    }

    static func day(of date: Date, zone: TimeZone = .current) -> DateComponents {
        calendar(zone: zone).dateComponents([.year, .month, .day], from: date)
    }

    static func date(_ day: DateComponents, zone: TimeZone = .current) -> Date {
        calendar(zone: zone).date(from: day) ?? Date()
    }

    /// Every episode from `from` to `to`, by day, ordered by air time then series name. The same
    /// series name, season, episode and release is listed once: anime addons repeat an episode
    /// under several ids (4a352b38).
    static func build(series: [CalendarSeries], now: Date, zone: TimeZone = .current, from: DateComponents, to: DateComponents) -> [Day] {
        var buckets: [String: (DateComponents, [Item])] = [:]
        var seen = Set<String>()
        let lower = key(from), upper = key(to)
        for entry in series {
            for episode in entry.episodes {
                guard let day = CalendarRelease.localDay(episode.released, zone: zone),
                      let releasedAt = CalendarRelease.instant(episode.released, zone: zone) else { continue }
                let dayKey = key(day)
                guard dayKey >= lower, dayKey <= upper else { continue }
                let identity = "\(entry.name.lowercased())|\(episode.season)|\(episode.episode)|\(episode.released)"
                guard seen.insert(identity).inserted else { continue }
                buckets[dayKey, default: (day, [])].1.append(
                    Item(series: entry, episode: episode, releasedAt: releasedAt, hasAired: releasedAt <= now)
                )
            }
        }
        return buckets.keys.sorted().map { dayKey in
            let (day, items) = buckets[dayKey]!
            return Day(date: day, items: items.sorted {
                ($0.releasedAt, $0.series.name.lowercased(), $0.episode.season, $0.episode.episode)
                    < ($1.releasedAt, $1.series.name.lowercased(), $1.episode.season, $1.episode.episode)
            })
        }
    }

    /// Six weeks from the week holding the 1st, starting on the locale's first weekday.
    static func monthGrid(year: Int, month: Int, today: DateComponents, days: [String: Day], zone: TimeZone = .current) -> [MonthCell] {
        let cal = calendar(zone: zone)
        guard let first = cal.date(from: DateComponents(year: year, month: month, day: 1)) else { return [] }
        let leading = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        guard let start = cal.date(byAdding: .day, value: -leading, to: first) else { return [] }
        return (0..<gridCells).compactMap { offset in
            guard let date = cal.date(byAdding: .day, value: offset, to: start) else { return nil }
            let components = cal.dateComponents([.year, .month, .day], from: date)
            let day = days[key(components)]
            var seenShows = Set<String>()
            let shows = (day?.items ?? []).filter { seenShows.insert($0.series.contentId).inserted }
            return MonthCell(
                date: components,
                inMonth: components.year == year && components.month == month,
                isToday: key(components) == key(today),
                day: day,
                artwork: shows.prefix(cellArtwork).map(\.series.poster),
                overflow: max(0, shows.count - cellArtwork)
            )
        }
    }

    /// The first day from today on, or the last day when everything is past.
    static func focusIndex(_ days: [Day], today: DateComponents) -> Int {
        let todayKey = key(today)
        return days.firstIndex { key($0.date) >= todayKey } ?? max(0, days.count - 1)
    }
}
