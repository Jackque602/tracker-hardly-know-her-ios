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
 */
public struct VisitDetector: Sendable {

    /// How far a fix may sit from the middle of a stay and still belong to it.
    public static let defaultRadiusMeters = 120.0

    /// Long enough that you went somewhere, rather than waited at a light.
    public static let defaultMinimumSeconds = 300.0

    public let radiusMeters: Double
    public let minimumSeconds: Double

    public init(
        radiusMeters: Double = VisitDetector.defaultRadiusMeters,
        minimumSeconds: Double = VisitDetector.defaultMinimumSeconds
    ) {
        self.radiusMeters = radiusMeters
        self.minimumSeconds = minimumSeconds
    }

    public func scan(_ points: [TrackPointRecord]) -> VisitScan {
        let fixes = points.sorted { $0.timestamp < $1.timestamp }
        guard !fixes.isEmpty else { return VisitScan(stays: [], resumeFrom: 0) }

        var stays: [Stay] = []
        var index = 0
        var openRunStart: Int?

        while index < fixes.count {
            var count = 1
            var sumLatitude = fixes[index].latitude
            var sumLongitude = fixes[index].longitude
            var lastInside = index
            var cursor = index + 1
            var departed = false

            while cursor < fixes.count {
                let centreLatitude = sumLatitude / Double(count)
                let centreLongitude = sumLongitude / Double(count)
                let away = Geo.distanceMeters(
                    centreLatitude, centreLongitude,
                    fixes[cursor].latitude, fixes[cursor].longitude
                )
                if away <= radiusMeters {
                    count += 1
                    sumLatitude += fixes[cursor].latitude
                    sumLongitude += fixes[cursor].longitude
                    lastInside = cursor
                    cursor += 1
                    continue
                }
                // One fix beyond the radius with the next one back inside is noise, not a trip to
                // the shops. Two in a row is a departure, and so is running out of fixes.
                if cursor + 1 < fixes.count {
                    let next = Geo.distanceMeters(
                        centreLatitude, centreLongitude,
                        fixes[cursor + 1].latitude, fixes[cursor + 1].longitude
                    )
                    if next <= radiusMeters {
                        cursor += 1
                        continue
                    }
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
            if seconds >= minimumSeconds, count > 1 {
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
}
