import Foundation

/// A run of fixes that stayed put: one arrival, one departure, one visit.
public struct Stay: Equatable, Sendable {
    /// The middle of the fixes that made up the stay, which is the best guess at where you were.
    public let latitude: Double
    public let longitude: Double
    public let arrival: Int64
    /// The last fix still inside the radius. Deliberately not the first one outside it.
    public let departure: Int64
    public let fixCount: Int

    public var seconds: Double { max(0, Double(departure - arrival) / 1000.0) }
}

/// What a scan found, and where the next one has to pick up.
public struct VisitScan: Equatable, Sendable {
    public let stays: [Stay]
    /**
     The timestamp a later scan must start from, inclusive.

     The last run of fixes may be somewhere you have not left yet, and a stay that is still
     happening cannot be measured. So the scan hands back the moment that run began and refuses to
     call it anything, and the next scan - with more fixes to go on - decides.

     This is always *at or before* the last fix, never after it: a departure needs a later fix to
     prove it, so the final fix's outcome is unknowable by definition. Re-reading one fix on the
     next scan is the price of never losing a visit at the seam.
     */
    public let resumeFrom: Int64
}

/**
 Finds the places you stopped, in a stream of fixes.

 A visit is an arrival and a stay, not a passing-through: a run of fixes that holds still inside a
 small radius for long enough to mean you went there rather than drove past. Counting fixes would
 say a day at a desk was three hundred visits and a motorway junction was one.

 **A visit ends when you are seen to leave, and only then.** A silence is not a departure. A phone
 sitting still emits almost nothing once the displacement filter has had its way, so most long
 holes in a stay are somebody not moving - and splitting on them would turn one night at home into
 two visits, every night. The cost is the other way round: if you slipped out and came back while
 nothing was recorded, that reads as one visit rather than two. Undercounting what was never
 observed is the honest direction for this app to be wrong in.

 **Dwelling for long enough is necessary but not sufficient.** Five minutes inside a hundred metres
 is also what bumper-to-bumper traffic looks like, and the centre of a stay moves with its own
 fixes, so a slow enough crawl would otherwise be followed for ever - a quarter of an hour at
 walking pace down one road, filed as a visit to whichever business the middle of it landed on. So
 a run has to pass three further tests before it counts as somewhere you went, all of them in
 ``heldStill(path:net:speedSamples:movingSamples:)``: it must not wander far from where it began, it must not have travelled in a straight line, and it must not have been reporting a
 vehicle's speed throughout.
 */
public struct VisitDetector: Sendable {

    /// How far a fix may sit from the middle of a stay and still belong to it.
    public static let defaultRadiusMeters = 120.0

    /// Long enough that you went somewhere, rather than waited at a light.
    public static let defaultMinimumSeconds = 300.0

    /**
     How far a stay may reach from the fix that started it.

     Twice the radius, so a stay still drifts across a car park with you rather than being cut in
     two at the edge of a circle pinned to wherever you first stood still - but cannot follow a
     crawl down a road indefinitely, which is what an unbounded moving centre would do.
     */
    public static let defaultMaxDriftMeters = 240.0

    /// Ending this near to where you began is staying put, whatever happened in between.
    public static let defaultSettledMeters = 60.0

    /**
     The most of a run's path that may have been progress rather than milling about.

     Net displacement over path length. A queue of traffic walks a line: it ends almost exactly as
     far from where it started as it actually travelled, so the ratio sits near one. Somebody
     pottering around a shop covers hundreds of metres and ends where they parked, so the ratio
     sits near zero. Half is a wide margin between the two.
     */
    public static let defaultMaxStraightness = 0.5

    /// A speed no one holds on foot: 2 m/s is 7.2 km/h.
    public static let defaultMovingSpeed = 2.0

    /// Below this many fixes with a speed on them, the hardware has not said anything worth hearing.
    public static let speedQuorum = 3

    public let radiusMeters: Double
    public let minimumSeconds: Double
    public let maxDriftMeters: Double
    public let settledMeters: Double
    public let maxStraightness: Double
    public let movingSpeed: Double

    public init(
        radiusMeters: Double = VisitDetector.defaultRadiusMeters,
        minimumSeconds: Double = VisitDetector.defaultMinimumSeconds,
        maxDriftMeters: Double = VisitDetector.defaultMaxDriftMeters,
        settledMeters: Double = VisitDetector.defaultSettledMeters,
        maxStraightness: Double = VisitDetector.defaultMaxStraightness,
        movingSpeed: Double = VisitDetector.defaultMovingSpeed
    ) {
        self.radiusMeters = radiusMeters
        self.minimumSeconds = minimumSeconds
        self.maxDriftMeters = maxDriftMeters
        self.settledMeters = settledMeters
        self.maxStraightness = maxStraightness
        self.movingSpeed = movingSpeed
    }

    public func scan(_ points: [TrackPointRecord]) -> VisitScan {
        let fixes = points.sorted { $0.timestamp < $1.timestamp }
        guard !fixes.isEmpty else { return VisitScan(stays: [], resumeFrom: 0) }

        var stays: [Stay] = []
        var index = 0
        var openRunStart: Int?

        while index < fixes.count {
            let anchorLatitude = fixes[index].latitude
            let anchorLongitude = fixes[index].longitude

            var count = 1
            var sumLatitude = anchorLatitude
            var sumLongitude = anchorLongitude
            var lastInside = index
            var cursor = index + 1
            var departed = false
            // Measured over the fixes actually taken into the run, so a tolerated outlier cannot
            // inflate the path and make a crawl look like somebody milling about.
            var pathMeters = 0.0
            var speedSamples = fixes[index].speed == nil ? 0 : 1
            var movingSamples = (fixes[index].speed ?? 0) > movingSpeed ? 1 : 0

            /// Whether a fix belongs to this run: close to its middle, and not far from its start.
            func belongs(_ at: Int, _ centreLatitude: Double, _ centreLongitude: Double) -> Bool {
                let away = Geo.distanceMeters(
                    centreLatitude, centreLongitude, fixes[at].latitude, fixes[at].longitude
                )
                guard away <= radiusMeters else { return false }
                let drift = Geo.distanceMeters(
                    anchorLatitude, anchorLongitude, fixes[at].latitude, fixes[at].longitude
                )
                return drift <= maxDriftMeters
            }

            while cursor < fixes.count {
                let centreLatitude = sumLatitude / Double(count)
                let centreLongitude = sumLongitude / Double(count)
                if belongs(cursor, centreLatitude, centreLongitude) {
                    pathMeters += Geo.distanceMeters(
                        fixes[lastInside].latitude, fixes[lastInside].longitude,
                        fixes[cursor].latitude, fixes[cursor].longitude
                    )
                    count += 1
                    sumLatitude += fixes[cursor].latitude
                    sumLongitude += fixes[cursor].longitude
                    if let speed = fixes[cursor].speed {
                        speedSamples += 1
                        if speed > movingSpeed { movingSamples += 1 }
                    }
                    lastInside = cursor
                    cursor += 1
                    continue
                }
                // One fix outside the run with the next one back inside is noise, not a trip to
                // the shops. Two in a row is a departure, and so is running out of fixes.
                if cursor + 1 < fixes.count, belongs(cursor + 1, centreLatitude, centreLongitude) {
                    cursor += 1
                    continue
                }
                departed = true
                break
            }

            let arrival = fixes[index].timestamp
            let departure = fixes[lastInside].timestamp
            let seconds = Double(departure - arrival) / 1000.0

            if !departed {
                // Whatever this is, it is not over. Leave it for the next scan to judge.
                openRunStart = index
                break
            }
            let net = Geo.distanceMeters(
                anchorLatitude, anchorLongitude,
                fixes[lastInside].latitude, fixes[lastInside].longitude
            )
            let stayed = seconds >= minimumSeconds && count > 1
                && heldStill(
                    path: pathMeters, net: net,
                    speedSamples: speedSamples, movingSamples: movingSamples
                )
            if stayed {
                stays.append(
                    Stay(
                        latitude: sumLatitude / Double(count),
                        longitude: sumLongitude / Double(count),
                        arrival: arrival,
                        departure: departure,
                        fixCount: count
                    )
                )
                index = cursor
            } else {
                // Not a stay. Step on by one rather than past the whole run, or a stop that
                // begins inside a slow crawl would never be found.
                index += 1
            }
        }

        return VisitScan(
            stays: stays,
            resumeFrom: fixes[openRunStart ?? (fixes.count - 1)].timestamp
        )
    }

    /**
     Whether a run that lasted long enough was actually somebody staying put.

     Long enough on its own cannot tell a visit from a jam, a level crossing, a ferry queue or a
     slow walk along a seafront, and every one of those would be filed under whichever business sat
     nearest the middle of it. Three questions separate them, and a run has to answer all three.

     *Did it go anywhere?* If it ended within ``settledMeters`` of where it began then no, whatever
     it did in between, and there is nothing more to ask.

     *Did it go there in a straight line?* Progress over distance covered. A queue of traffic ends
     nearly as far down the road as it actually drove; somebody walking the aisles of a shop covers
     far more ground than the gap between where they came in and where they went out.

     *Was the hardware reporting a vehicle?* Only when it said so on enough fixes to mean it, and
     said so on all of them. A phone on a car seat in traffic reports a speed; a phone on a table
     reports nothing CoreLocation is willing to stand behind, and a GPX from another app carries no
     speeds at all, so this question most often goes unasked.
     */
    private func heldStill(
        path: Double, net: Double, speedSamples: Int, movingSamples: Int
    ) -> Bool {
        if speedSamples >= VisitDetector.speedQuorum, movingSamples == speedSamples { return false }
        if net <= settledMeters { return true }
        return net <= path * maxStraightness
    }
}
