import Foundation

/// A town, as far as anything can be told apart: its name, and what it sits inside.
public struct TownKey: Hashable, Sendable {
    public let locality: String
    public let adminArea: String?
    public let countryCode: String?

    public init(locality: String, adminArea: String? = nil, countryCode: String? = nil) {
        self.locality = locality
        self.adminArea = adminArea
        self.countryCode = countryCode
    }

    /// "Middletown, DE" - whatever of it is known, narrowest first.
    public var label: String {
        let parts = [locality, adminArea].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.joined(separator: ", ")
    }
}

/// One stay, reduced to the town it happened in and when.
public struct TownStay: Equatable, Sendable {
    /// Nil where nothing is known about the town, which is not the same as somewhere else.
    public let town: TownKey?
    public let arrival: Int64
    public let departure: Int64

    public init(town: TownKey?, arrival: Int64, departure: Int64) {
        self.town = town
        self.arrival = arrival
        self.departure = departure
    }

    public var seconds: Double { max(0, Double(departure - arrival) / 1000.0) }
}

/// How often you have been to one town, and how long you spent there.
public struct Town: Identifiable, Equatable, Sendable {
    public let key: TownKey
    /// Separate times you went there, which is not the same as the number of stops you made.
    public let trips: Int
    /// Individual stops, across all of those trips.
    public let stops: Int
    public let seconds: Double
    public let firstSeen: Int64
    public let lastSeen: Int64

    public var id: TownKey { key }
    public var label: String { key.label }
}

/**
 Turns the stops you made into the towns you went to.

 Built on top of the stops rather than on the fog, deliberately. The map knows every town you have
 driven through, and driving through a town is not being there: counting uncovered ground would say
 you had visited every village on the way to the airport. A town you went to is a town you stopped
 in, so this reads the visits and nothing else.

 **A trip is not a stop.** Running three errands around one town in an afternoon is one visit to the
 town and three visits to places in it, and both figures are worth having. So a trip is a *run* of
 stops in the same town, and the two things that end a run are the same two that end anything else
 in this app: being seen somewhere else, or a long enough silence.
 */
public enum TownRollup {

    /**
     How long a break between two stops in one town makes them two separate trips.

     Six hours. Leaving a warehouse at five and stopping at a restaurant up the road at seven is one
     evening in town; the same two stops a day apart are not. Unlike ``VisitDetector``, which refuses
     to treat silence as a departure at all, a gap has to count for something here - a town you only
     ever make one kind of stop in would otherwise collapse into a single unending trip, eleven
     visits to the same warehouse reading as one visit to the town.
     */
    public static let defaultBreakSeconds = 6.0 * 3600.0

    /**
     The towns in a set of stops, most-visited first.

     Stops whose town is unknown are stepped over rather than treated as somewhere else: a place
     the geocoder has not answered for yet, or a lay-by that has no town, should not split a trip in
     two. It should not join two either, and it does not - the run simply carries on past it.
     */
    public static func of(_ stays: [TownStay], breakSeconds: Double = defaultBreakSeconds) -> [Town] {
        var trips: [TownKey: Int] = [:]
        var stops: [TownKey: Int] = [:]
        var seconds: [TownKey: Double] = [:]
        var first: [TownKey: Int64] = [:]
        var last: [TownKey: Int64] = [:]

        var running: TownKey?
        var leftAt: Int64 = 0

        for stay in stays.sorted(by: { $0.arrival < $1.arrival }) {
            guard let town = stay.town, !town.locality.isEmpty else { continue }
            let apart = Double(stay.arrival - leftAt) / 1000.0
            if town != running || apart > breakSeconds {
                trips[town, default: 0] += 1
            }
            running = town
            leftAt = max(leftAt, stay.departure)
            stops[town, default: 0] += 1
            seconds[town, default: 0] += stay.seconds
            first[town] = min(first[town] ?? stay.arrival, stay.arrival)
            last[town] = max(last[town] ?? stay.departure, stay.departure)
        }

        return trips.keys.map { town in
            Town(
                key: town,
                trips: trips[town] ?? 0,
                stops: stops[town] ?? 0,
                seconds: seconds[town] ?? 0,
                firstSeen: first[town] ?? 0,
                lastSeen: last[town] ?? 0
            )
        }
        .sorted {
            if $0.trips != $1.trips { return $0.trips > $1.trips }
            if $0.seconds != $1.seconds { return $0.seconds > $1.seconds }
            return $0.label < $1.label
        }
    }
}
