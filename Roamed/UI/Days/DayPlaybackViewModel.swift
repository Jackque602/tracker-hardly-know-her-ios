import Foundation
import Combine
import CoreLocation
import MapKit
import RoamedCore

/// How fast the replay runs, against a day that otherwise takes half a minute end to end.
enum PlaybackSpeed: Double, CaseIterable, Identifiable {
    case quarter = 0.25
    case half = 0.5
    case normal = 1
    case double = 2
    case quadruple = 4

    var id: Double { rawValue }

    var label: String {
        switch self {
        case .quarter: return "¼×"
        case .half: return "½×"
        case .normal: return "1×"
        case .double: return "2×"
        case .quadruple: return "4×"
        }
    }
}

/// Which of the two ways of crossing a gap the user picked.
enum GapFillKind {
    case straight
    case roads
}

@MainActor
final class DayPlaybackViewModel: ObservableObject {

    /// A whole day's movement takes this long at 1x, however much of it there was.
    static let baseDurationSeconds = 30.0

    @Published private(set) var day = DayPath(points: [])
    @Published private(set) var cursor: PathCursor?
    @Published private(set) var playhead: Double = 0
    @Published private(set) var loading = true
    @Published private(set) var isPlaying = false
    /// Names whatever slow thing is happening, or nil when nothing is.
    @Published private(set) var busy: String?
    @Published var message: String?
    @Published var speed: PlaybackSpeed = .normal {
        didSet { if isPlaying { restartTicking() } }
    }
    /// Gaps already crossed, so a row cannot be filled twice by accident.
    @Published private(set) var filled = Set<Int64>()

    let recordedDay: RecordedDay

    private let exploration: ExplorationRepository
    private let settingsStore: SettingsStore
    private var ticker: Task<Void, Never>?

    init(
        recordedDay: RecordedDay,
        exploration: ExplorationRepository,
        settingsStore: SettingsStore
    ) {
        self.recordedDay = recordedDay
        self.exploration = exploration
        self.settingsStore = settingsStore
    }

    /// Recorded seconds the playhead covers for each second of real time.
    var rate: Double {
        max(1.0, day.playbackSeconds / DayPlaybackViewModel.baseDurationSeconds) * speed.rawValue
    }

    /// How much faster than life the replay is running, for the label under the controls.
    var timesRealSpeed: Int { Int(rate.rounded()) }

    var progress: Double {
        day.playbackSeconds > 0 ? playhead / day.playbackSeconds : 0
    }

    var isFinished: Bool { playhead >= day.playbackSeconds && day.playbackSeconds > 0 }

    func load() async {
        guard let window = LocalDate.range(of: recordedDay.date) else {
            loading = false
            message = "Could not work out which hours \(recordedDay.date) covers."
            return
        }
        day = await exploration.dayPath(from: window.start, to: window.end)
        cursor = day.cursor(atPlaybackSecond: 0)
        loading = false
    }

    // MARK: - The playhead

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            // Starting again from the end should replay, not sit there doing nothing.
            if isFinished { seek(to: 0) }
            isPlaying = true
            restartTicking()
        }
    }

    func pause() {
        isPlaying = false
        ticker?.cancel()
        ticker = nil
    }

    func seek(to second: Double) {
        playhead = min(max(second, 0), day.playbackSeconds)
        cursor = day.cursor(atPlaybackSecond: playhead)
    }

    func scrub(toFraction fraction: Double) {
        seek(to: fraction * day.playbackSeconds)
    }

    private func restartTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 33_000_000)
                guard let self, self.isPlaying else { return }
                let now = Date()
                let elapsed = now.timeIntervalSince(last)
                last = now
                self.seek(to: self.playhead + elapsed * self.rate)
                if self.isFinished { self.pause() }
            }
        }
    }

    // MARK: - Crossing a gap

    /**
     Fills in ground the tracker missed, because you say you crossed it.

     Nothing here guesses a route. A straight fill walks the great circle, which is what a flight
     does and why it is recorded as flown; a road fill asks the maps service for the roads and
     records the result as travelled, like any other drive.
     */
    func fill(_ gap: TrackGap, with kind: GapFillKind) async {
        guard busy == nil else { return }
        pause()
        let settings = settingsStore.settings
        busy = kind == .roads ? "Finding a route…" : "Uncovering the line…"
        defer { busy = nil }

        do {
            let fill: GapFill
            switch kind {
            case .straight:
                fill = .straightLine
            case .roads:
                let route = try await roadRoute(from: gap.from, to: gap.to)
                fill = .roads(route)
            }
            let added = try await exploration.fillGap(
                from: gap.from, to: gap.to, with: fill, settings: settings
            )
            filled.insert(gap.id)
            message = added == 0
                ? "That ground was already uncovered."
                : "Uncovered \(added) new squares across the gap."
        } catch {
            message = describeError(error)
        }
    }

    /// The roads between the two ends of a gap, dated across the hours the gap covers.
    private func roadRoute(
        from: TrackPointRecord, to: TrackPointRecord
    ) async throws -> [TrackPointRecord] {
        let coordinates = try await PlaceLookup.drivingRoute(
            from: CLLocationCoordinate2D(latitude: from.latitude, longitude: from.longitude),
            to: CLLocationCoordinate2D(latitude: to.latitude, longitude: to.longitude)
        )
        return PlaceLookup.stamp(coordinates, from: from.timestamp, to: to.timestamp)
    }

    // MARK: - Keeping one

    /// Renders the replay to a video and puts it in the photo library.
    func saveToPhotos(dark: Bool) async {
        guard busy == nil else { return }
        guard !day.isEmpty else {
            message = "There is no path to save for that day."
            return
        }
        pause()
        busy = "Rendering the video…"
        defer { busy = nil }

        let day = self.day
        let seconds = DayPlaybackViewModel.baseDurationSeconds / speed.rawValue
        do {
            let frames = try await PathMovieRenderer.prepare(day: day, dark: dark)
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("roamed-\(recordedDay.date).mp4")
            try await Task.detached(priority: .userInitiated) {
                try PathMovieRenderer.write(day: day, frames: frames, seconds: seconds, to: url)
            }.value
            try await PathMovieRenderer.saveToPhotos(url)
            try? FileManager.default.removeItem(at: url)
            message = "Saved \(recordedDay.date) to your photos."
        } catch {
            message = describeError(error)
        }
    }
}

