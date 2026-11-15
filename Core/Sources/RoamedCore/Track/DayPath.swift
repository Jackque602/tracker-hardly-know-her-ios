import Foundation

/// One unbroken run of fixes - ground the tracker actually watched you cross.
public struct TrackLeg: Equatable, Sendable {
    public let points: [TrackPointRecord]
    /// Recorded seconds from the leg's first fix to its last.
    public let seconds: Double
    public let distanceMeters: Double

    public var start: Int64 { points.first?.timestamp ?? 0 }
    public var end: Int64 { points.last?.timestamp ?? 0 }

    init(points: [TrackPointRecord]) {
        self.points = points
        let first = points.first?.timestamp ?? 0
        let last = points.last?.timestamp ?? 0
        self.seconds = max(0, Double(last - first) / 1000.0)
        var travelled = 0.0
        for index in 1..<max(1, points.count) {
            travelled += Geo.distanceMeters(
                points[index - 1].latitude, points[index - 1].longitude,
                points[index].latitude, points[index].longitude
            )
        }
        self.distanceMeters = travelled
    }
}

/**
 The hole between two legs: the app has a fix either side and no idea what happened between them.

 Not every hole is a missing journey. A phone sitting on a desk emits almost nothing once the
 displacement filter has had its way, so most gaps in a day are somebody standing still - metres
 apart and hours long. ``isStationary`` tells those from the ones where you genuinely went
 somewhere unwatched, which are the only ones worth offering to fill in.
 */
public struct TrackGap: Equatable, Sendable, Identifiable {
    public let from: TrackPointRecord
    public let to: TrackPointRecord
    public let distanceMeters: Double
    public let seconds: Double

    /// Identified by when it began, which is unique within a day.
    public var id: Int64 { from.timestamp }

    /// Close enough together that nobody went anywhere; a pause, not a missing route.
    public var isStationary: Bool { distanceMeters < DayPath.stationaryGapMeters }

    /// Far enough and fast enough that the only sane explanation is a flight.
    public var looksFlown: Bool { isFlight(distanceMeters, seconds) }

    init(from: TrackPointRecord, to: TrackPointRecord) {
        self.from = from
        self.to = to
        self.distanceMeters = Geo.distanceMeters(
            from.latitude, from.longitude, to.latitude, to.longitude
        )
        self.seconds = max(0, Double(to.timestamp - from.timestamp) / 1000.0)
    }
}

/// Where the playhead is, and which fix it has most recently passed.
public struct PathCursor: Equatable, Sendable {
    public let legIndex: Int
    /// The last fix at or before the playhead, within that leg.
    public let pointIndex: Int
    public let latitude: Double
    public let longitude: Double
    /// The wall-clock moment being replayed, so the player can show the time of day.
    public let timestamp: Int64
}

/**
 One day's recorded fixes, cut into the runs the app is willing to call a journey.

 The cut is made by ``isOneLeg(_:_:)`` - the same rule the fog uses to decide whether to uncover
 the ground between two fixes, and the trail uses to decide whether to draw a line. If playback
 drew a line the fog would not fill, the animation would be claiming a route nobody watched.

 Playback runs on *recorded* time with the gaps taken out. A day is mostly holes - parked, asleep,
 indoors - and an animation that honoured them would be a dot sitting still for twenty-two hours.
 So the timeline is the legs laid end to end, and a gap is a cut rather than a wait.
 */
public struct DayPath: Equatable, Sendable {

    /// Under this, a gap is somebody standing still rather than a journey nobody saw.
    public static let stationaryGapMeters = 250.0

    /**
     The least of the timeline any one leg gets, in recorded seconds.

     A leg can be a single fix, or two fixes a second apart, and such a leg has no duration to
     spend. Laid out honestly it would occupy no time at all and the playhead would step straight
     over it, so a stop you actually made would never appear. Two seconds is enough to see and
     small enough not to distort a day.
     */
    public static let minimumLegSeconds = 2.0

    public let legs: [TrackLeg]
    public let gaps: [TrackGap]

    /// Seconds of recorded movement, which is what the playhead travels through.
    public let playbackSeconds: Double
    public let distanceMeters: Double

    /// First and last fix of the day, gaps included.
    public let start: Int64
    public let end: Int64

    public var isEmpty: Bool { legs.isEmpty }

    /// The gaps worth offering to fill: somewhere was crossed, and nobody watched it happen.
    public var fillableGaps: [TrackGap] { gaps.filter { !$0.isStationary } }

    /// Where each leg begins on the playback timeline, in recorded seconds.
    private let legOffsets: [Double]

    public init(points: [TrackPointRecord]) {
        let ordered = points.sorted { $0.timestamp < $1.timestamp }
        var legs: [TrackLeg] = []
        var gaps: [TrackGap] = []
        var current: [TrackPointRecord] = []

        for point in ordered {
            if let previous = current.last {
                let moved = Geo.distanceMeters(
                    previous.latitude, previous.longitude, point.latitude, point.longitude
                )
                let elapsed = Double(point.timestamp - previous.timestamp) / 1000.0
                if !isOneLeg(moved, elapsed) {
                    legs.append(TrackLeg(points: current))
                    gaps.append(TrackGap(from: previous, to: point))
                    current = []
                }
            }
            current.append(point)
        }
        if !current.isEmpty { legs.append(TrackLeg(points: current)) }

        self.legs = legs
        self.gaps = gaps
        self.start = ordered.first?.timestamp ?? 0
        self.end = ordered.last?.timestamp ?? 0
        self.distanceMeters = legs.reduce(0.0) { $0 + $1.distanceMeters }

        var offsets: [Double] = []
        var running = 0.0
        for leg in legs {
            offsets.append(running)
            running += max(leg.seconds, DayPath.minimumLegSeconds)
        }
        self.legOffsets = offsets
        self.playbackSeconds = running
    }

    /// The box the whole day fits in, for framing the map before playback starts.
    public func bounds() -> GeoBounds? {
        var north = -Double.infinity, south = Double.infinity
        var west = Double.infinity, east = -Double.infinity
        var any = false
        for leg in legs {
            for point in leg.points {
                any = true
                north = max(north, point.latitude)
                south = min(south, point.latitude)
                west = min(west, point.longitude)
                east = max(east, point.longitude)
            }
        }
        guard any else { return nil }
        return GeoBounds(north: north, south: south, west: west, east: east)
    }

    /**
     Where the playhead sits after `second` recorded seconds of movement.

     Clamped at both ends, so scrubbing past either edge parks on the first or last fix rather
     than returning nothing and blanking the screen mid-drag.
     */
    public func cursor(atPlaybackSecond second: Double) -> PathCursor? {
        guard !legs.isEmpty else { return nil }
        let clamped = min(max(second, 0), playbackSeconds)

        // The last leg whose slice of the timeline has already begun.
        var legIndex = 0
        for (index, offset) in legOffsets.enumerated() where offset <= clamped {
            legIndex = index
        }
        let leg = legs[legIndex]
        // A leg given more timeline than it recorded is played slowly rather than stretched past
        // its own last fix, so the clock on screen never runs past the fix it is showing.
        let intoLeg = min(clamped - legOffsets[legIndex], leg.seconds)

        guard leg.points.count > 1 else {
            let only = leg.points[0]
            return PathCursor(
                legIndex: legIndex, pointIndex: 0,
                latitude: only.latitude, longitude: only.longitude, timestamp: only.timestamp
            )
        }

        let target = leg.start + Int64(intoLeg * 1000.0)
        var pointIndex = 0
        for (index, point) in leg.points.enumerated() where point.timestamp <= target {
            pointIndex = index
        }
        if pointIndex >= leg.points.count - 1 {
            let last = leg.points[leg.points.count - 1]
            return PathCursor(
                legIndex: legIndex, pointIndex: leg.points.count - 1,
                latitude: last.latitude, longitude: last.longitude, timestamp: last.timestamp
            )
        }

        let before = leg.points[pointIndex]
        let after = leg.points[pointIndex + 1]
        let span = Double(after.timestamp - before.timestamp)
        let fraction = span > 0 ? Double(target - before.timestamp) / span : 0.0
        let here = Geo.interpolate(
            before.latitude, before.longitude, after.latitude, after.longitude,
            min(max(fraction, 0), 1)
        )
        return PathCursor(
            legIndex: legIndex, pointIndex: pointIndex,
            latitude: here.latitude, longitude: here.longitude, timestamp: target
        )
    }
}
