import Foundation
import Combine
import RoamedCore

/// How big a step the transport buttons take, and how fast playback walks the years.
enum TimeStep: String, CaseIterable, Identifiable {
    case day = "Day"
    case month = "Month"
    case year = "Year"

    var id: String { rawValue }

    var component: Calendar.Component {
        switch self {
        case .day: return .day
        case .month: return .month
        case .year: return .year
        }
    }
}

/// Which way playback is running, if it is running at all.
enum TimeDirection {
    case backwards
    case forwards
}

/**
 Winding the whole map back through its own history.

 Holds a ``FogHistory`` - a second copy of every square uncovered, sorted by when it appeared - for
 exactly as long as the panel is open, and throws it away when the panel shuts. That copy is the
 price of scrubbing smoothly, and it is not a price anything should be paying while nobody is
 looking at it.

 **What is shown is a snapshot taken when the panel opened.** Fixes arriving while you scrub do not
 appear; the map catches up when you close it. Live tracking and a wound-back map are contradictory
 things to ask of one overlay, and the snapshot is the honest way to refuse.
 */
@MainActor
final class TimeMachineViewModel: ObservableObject {

    @Published private(set) var history: FogHistory?
    @Published private(set) var loading = false
    @Published private(set) var playing: TimeDirection?
    @Published private(set) var shownTime: Int64 = 0
    /// Bumped whenever the fog on display changes, which is what tells the renderer to redraw.
    @Published private(set) var version: Int64 = 0
    @Published private(set) var shownCount = 0
    @Published private(set) var shownAreaSquareMeters = 0.0

    @Published var step: TimeStep = .month {
        didSet { if oldValue != step { stop() } }
    }
    @Published var speed: PlaybackSpeed = .normal {
        didSet { if oldValue != speed, playing != nil { restart() } }
    }

    private let exploration: ExplorationRepository
    private var ticker: Task<Void, Never>?

    init(exploration: ExplorationRepository) {
        self.exploration = exploration
    }

    var isOpen: Bool { history != nil || loading }

    /// Whether there is any history worth scrubbing - one day's worth is a slider with no travel.
    var hasRange: Bool {
        guard let history else { return false }
        return history.end > history.start
    }

    var start: Int64 { history?.start ?? 0 }
    var end: Int64 { history?.end ?? 0 }
    var undatedCount: Int { history?.undatedCount ?? 0 }
    var isAtEnd: Bool { shownTime >= end }

    /// Where the slider sits, 0 at the first square ever uncovered and 1 at the most recent.
    var fraction: Double {
        get {
            guard end > start else { return 1 }
            return Double(shownTime - start) / Double(end - start)
        }
        set {
            guard end > start else { return }
            seek(to: start + Int64((Double(end - start) * min(max(newValue, 0), 1)).rounded()))
        }
    }

    func open() async {
        guard history == nil, !loading else { return }
        loading = true
        let built = await exploration.fogHistory()
        history = built
        shownTime = built.shownTime
        readBack()
        loading = false
    }

    func close() {
        stop()
        history = nil
        shownCount = 0
        shownAreaSquareMeters = 0
        version &+= 1
    }

    func seek(to time: Int64) {
        guard let history else { return }
        let clamped = min(max(time, history.start), history.end)
        guard clamped != shownTime else { return }
        history.show(asOf: clamped)
        shownTime = clamped
        readBack()
    }

    /// One step in the chosen unit, which is also what the transport buttons do while paused.
    func nudge(_ direction: TimeDirection) {
        seek(to: moved(shownTime, by: direction == .forwards ? 1 : -1))
    }

    func play(_ direction: TimeDirection) {
        if playing == direction {
            stop()
            return
        }
        // Running forward from the end has nowhere to go, so start again from the beginning.
        if direction == .forwards, shownTime >= end { seek(to: start) }
        if direction == .backwards, shownTime <= start { seek(to: end) }
        playing = direction
        restart()
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        playing = nil
    }

    func rewindToStart() { stop(); seek(to: start) }
    func jumpToToday() { stop(); seek(to: end) }

    private func restart() {
        ticker?.cancel()
        guard let direction = playing else { return }
        let gap = UInt64(TimeMachineViewModel.secondsPerStep / speed.rawValue * 1_000_000_000)
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: gap)
                guard !Task.isCancelled, let self else { return }
                let before = self.shownTime
                self.nudge(direction)
                // Either end of the history is the end of the run; nothing loops round by itself.
                if self.shownTime == before { self.stop(); return }
            }
        }
    }

    private func readBack() {
        guard let history else { return }
        shownCount = history.shownCount
        shownAreaSquareMeters = history.shownAreaSquareMeters
        version &+= 1
    }

    private func moved(_ time: Int64, by count: Int) -> Int64 {
        let from = Date(timeIntervalSince1970: Double(time) / 1000.0)
        guard let to = Calendar.current.date(byAdding: step.component, value: count, to: from) else {
            return time
        }
        return Int64(to.timeIntervalSince1970 * 1000)
    }

    /// One step every third of a second at 1x, so a decade of months runs in about forty seconds.
    private static let secondsPerStep = 0.34
}
