import SwiftUI
import RoamedCore

/**
 The days you can replay.

 Only days with fixes in them appear, because a day you stayed in has nothing to animate. How far
 back the list reaches is the retention setting's business, not this screen's: it shows the most
 recent seven it can find, and says so plainly when raw fixes are not being kept at all.
 */
@MainActor
struct DaysScreen: View {

    /// A week of replays, which is what the app promises to keep around.
    static let dayCount = 7

    @EnvironmentObject private var settingsStore: SettingsStore
    @State private var days: [RecordedDay] = []
    @State private var discovery: [String: DayDiscovery] = [:]
    @State private var loading = true

    private let container: AppContainer

    init(container: AppContainer) {
        self.container = container
    }

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if days.isEmpty {
                    empty
                } else {
                    list
                }
            }
            .navigationTitle("Days")
            .navigationBarTitleDisplayMode(.inline)
        }
        .task { await reload() }
    }

    private var list: some View {
        List {
            Section {
                ForEach(days) { day in
                    NavigationLink {
                        DayPlaybackView(recordedDay: day, container: container)
                    } label: {
                        DayRow(day: day, discovery: discovery[day.date])
                    }
                }
            } footer: {
                Text(
                    "The last \(DaysScreen.dayCount) days you recorded anything. Open one to watch "
                        + "it play back, fill in any gaps, or save it to your photos. The figure "
                        + "beside a day is how many grid squares it uncovered that nothing had "
                        + "reached before."
                )
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await reload() }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Nothing to replay yet", systemImage: "play.slash")
        } description: {
            if settingsStore.settings.keepRawFixesDays == 0 {
                Text(
                    "Raw fixes are not being stored, so there is no path to animate. Settings → "
                        + "Your data → Keep raw fixes for will turn that back on. The uncovered "
                        + "map is unaffected either way."
                )
            } else {
                Text("Turn tracking on and go somewhere; the day will show up here.")
            }
        }
    }

    private func reload() async {
        days = await container.exploration.recordedDays(limit: DaysScreen.dayCount)
        discovery = await container.exploration.newGroundByDay()
        loading = false
    }
}

private struct DayRow: View {
    let day: RecordedDay
    /// Nil on a day that uncovered nothing new, which is most days on a familiar route.
    let discovery: DayDiscovery?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(DayFormat.heading(day.date))
                    .font(.body)
                if let discovery, discovery.newCells > 0 {
                    Text("+\(discovery.newCells)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(RoamedTheme.accent)
                        .accessibilityLabel("\(discovery.newCells) new squares")
                }
            }
            Text(
                "\(DayFormat.clock(day.firstFix)) – \(DayFormat.clock(day.lastFix))"
                    + " · \(day.fixCount) fixes"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}

/// Dates and times as a person reads them, in whatever locale the phone is set to.
enum DayFormat {

    private static let lock = NSLock()

    private static let isoDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let weekday: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMM")
        return formatter
    }()

    private static let time: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    /// "Today", "Yesterday", or the weekday and date.
    static func heading(_ isoDate: String) -> String {
        lock.lock()
        let parsed = isoDay.date(from: isoDate)
        lock.unlock()
        guard let parsed else { return isoDate }
        if Calendar.current.isDateInToday(parsed) { return "Today" }
        if Calendar.current.isDateInYesterday(parsed) { return "Yesterday" }
        lock.lock()
        defer { lock.unlock() }
        return weekday.string(from: parsed)
    }

    private static let shortDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter
    }()

    /// "Today", "Yesterday", or a bare "4 Sep" - short enough for a column beside a bar.
    static func shortDay(_ isoDate: String) -> String {
        lock.lock()
        let parsed = isoDay.date(from: isoDate)
        lock.unlock()
        guard let parsed else { return isoDate }
        if Calendar.current.isDateInToday(parsed) { return "Today" }
        if Calendar.current.isDateInYesterday(parsed) { return "Yest." }
        lock.lock()
        defer { lock.unlock() }
        return shortDate.string(from: parsed)
    }

    static func clock(_ epochMillis: Int64) -> String {
        lock.lock()
        defer { lock.unlock() }
        return time.string(from: Date(timeIntervalSince1970: Double(epochMillis) / 1000.0))
    }

    private static let relativeTime: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private static let dayAndTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    /// "2 wk ago", for the last time somewhere was visited.
    static func relative(_ epochMillis: Int64) -> String {
        lock.lock()
        defer { lock.unlock() }
        return relativeTime.localizedString(
            for: Date(timeIntervalSince1970: Double(epochMillis) / 1000.0), relativeTo: Date()
        )
    }

    static func dateAndTime(_ epochMillis: Int64) -> String {
        lock.lock()
        defer { lock.unlock() }
        return dayAndTime.string(from: Date(timeIntervalSince1970: Double(epochMillis) / 1000.0))
    }

    /// A long total as "3 d 4 h", which is how time at a place adds up.
    static func spell(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole) s" }
        let minutes = whole / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        if hours < 24 {
            return minutes % 60 == 0 ? "\(hours) h" : "\(hours) h \(minutes % 60) min"
        }
        let days = hours / 24
        return hours % 24 == 0 ? "\(days) d" : "\(days) d \(hours % 24) h"
    }

    /// A duration as "1 h 24 m", for a gap's length.
    static func duration(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        if whole < 60 { return "\(whole) s" }
        let minutes = whole / 60
        if minutes < 60 { return "\(minutes) min" }
        return "\(minutes / 60) h \(minutes % 60) min"
    }
}
