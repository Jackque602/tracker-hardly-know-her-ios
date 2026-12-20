import XCTest
@testable import RoamedCore

final class TownRollupTests: XCTestCase {

    private let base: Int64 = 1_700_000_000_000
    private let middletown = TownKey(locality: "Middletown", adminArea: "DE", countryCode: "US")
    private let newark = TownKey(locality: "Newark", adminArea: "DE", countryCode: "US")

    /// A stop in `town`, `hoursIn` hours after the start, lasting `minutes`.
    private func stop(
        _ town: TownKey?, hoursIn: Double, minutes: Double = 30
    ) -> TownStay {
        let arrival = base + Int64(hoursIn * 3_600_000)
        return TownStay(
            town: town, arrival: arrival, departure: arrival + Int64(minutes * 60_000)
        )
    }

    private func town(_ towns: [Town], _ key: TownKey) throws -> Town {
        try XCTUnwrap(towns.first { $0.key == key }, "\(key.locality) is missing")
    }

    func testNoStopsIsNoTowns() {
        XCTAssertTrue(TownRollup.of([]).isEmpty)
    }

    func testOneStopIsOneTripToOneTown() throws {
        let towns = TownRollup.of([stop(middletown, hoursIn: 0)])
        XCTAssertEqual(towns.count, 1)
        let only = try town(towns, middletown)
        XCTAssertEqual(only.trips, 1)
        XCTAssertEqual(only.stops, 1)
        XCTAssertEqual(only.seconds, 30 * 60, accuracy: 1)
    }

    /**
     Three errands around one town in an afternoon is one visit to the town.

     Both numbers are worth having and they are not the same number: three places, one trip. A town
     that counted stops would say somebody who does their shopping in one place goes there far less
     often than somebody who spreads it over three.
     */
    func testErrandsAroundOneTownAreOneTrip() throws {
        let towns = TownRollup.of([
            stop(middletown, hoursIn: 0),
            stop(middletown, hoursIn: 1),
            stop(middletown, hoursIn: 2),
        ])
        let only = try town(towns, middletown)
        XCTAssertEqual(only.trips, 1, "one afternoon in town")
        XCTAssertEqual(only.stops, 3, "but three stops made in it")
    }

    func testBeingSeenInAnotherTownEndsTheTrip() throws {
        let towns = TownRollup.of([
            stop(middletown, hoursIn: 0),
            stop(newark, hoursIn: 1),
            stop(middletown, hoursIn: 2),
        ])
        XCTAssertEqual(try town(towns, middletown).trips, 2, "there, away, and back is twice")
        XCTAssertEqual(try town(towns, newark).trips, 1)
    }

    /**
     Eleven trips to one warehouse are eleven trips to the town it is in.

     This is why a gap has to count for something. ``VisitDetector`` refuses to read silence as a
     departure, and rightly - but a town where you only ever make one kind of stop would then
     collapse into a single unending trip, because nothing is ever seen in between.
     */
    func testGoingBackDayAfterDayCountsEachTime() throws {
        let stops = (0..<11).map { stop(middletown, hoursIn: Double($0) * 24, minutes: 45) }
        let only = try town(TownRollup.of(stops), middletown)
        XCTAssertEqual(only.trips, 11)
        XCTAssertEqual(only.stops, 11)
    }

    func testAnEveningOfTwoStopsIsOneTripButTwoDaysIsTwo() throws {
        let evening = TownRollup.of([
            stop(middletown, hoursIn: 0, minutes: 30),
            // Leaves at half past five, back out at seven: still the same evening.
            stop(middletown, hoursIn: 1.5, minutes: 60),
        ])
        XCTAssertEqual(try town(evening, middletown).trips, 1)

        let nextDay = TownRollup.of([
            stop(middletown, hoursIn: 0, minutes: 30),
            stop(middletown, hoursIn: 18, minutes: 60),
        ])
        XCTAssertEqual(try town(nextDay, middletown).trips, 2)
    }

    func testTheBreakIsConfigurable() throws {
        let stops = [stop(middletown, hoursIn: 0, minutes: 30), stop(middletown, hoursIn: 3)]
        XCTAssertEqual(try town(TownRollup.of(stops), middletown).trips, 1, "within six hours")
        XCTAssertEqual(
            try town(TownRollup.of(stops, breakSeconds: 3600), middletown).trips, 2,
            "but not within one"
        )
    }

    /**
     Somewhere with no town neither splits a trip nor joins two.

     A place the geocoder has not answered for yet, or a lay-by that genuinely has no town, says
     nothing either way about whether you left - so the run carries straight on past it.
     */
    func testAStopWithNoTownDoesNotSplitATrip() throws {
        let towns = TownRollup.of([
            stop(middletown, hoursIn: 0),
            stop(nil, hoursIn: 1),
            stop(middletown, hoursIn: 2),
        ])
        XCTAssertEqual(towns.count, 1, "the unknown stop is not a town of its own")
        XCTAssertEqual(try town(towns, middletown).trips, 1)
        XCTAssertEqual(try town(towns, middletown).stops, 2, "and it is not counted as one of ours")
    }

    func testAnEmptyLocalityIsAsUnknownAsNone() {
        let blank = TownKey(locality: "", adminArea: "DE", countryCode: "US")
        XCTAssertTrue(TownRollup.of([stop(blank, hoursIn: 0)]).isEmpty)
    }

    /// Two towns of the same name in different states are two towns.
    func testTheSameNameInTwoStatesIsTwoTowns() {
        let towns = TownRollup.of([
            stop(TownKey(locality: "Middletown", adminArea: "DE", countryCode: "US"), hoursIn: 0),
            stop(TownKey(locality: "Middletown", adminArea: "NY", countryCode: "US"), hoursIn: 48),
        ])
        XCTAssertEqual(towns.count, 2)
    }

    func testTownsAreRankedByHowOftenYouWentThere() {
        let stops =
            (0..<3).map { stop(newark, hoursIn: Double($0) * 24) }
            + (0..<6).map { stop(middletown, hoursIn: Double($0) * 24 + 8) }
        let towns = TownRollup.of(stops)
        XCTAssertEqual(towns.map(\.key.locality), ["Middletown", "Newark"])
    }

    func testFirstAndLastSpanEveryTrip() throws {
        let stops = (0..<4).map { stop(middletown, hoursIn: Double($0) * 24, minutes: 45) }
        let only = try town(TownRollup.of(stops), middletown)
        XCTAssertEqual(only.firstSeen, base)
        XCTAssertEqual(only.lastSeen, base + Int64(3 * 24 * 3_600_000) + 45 * 60_000)
        XCTAssertEqual(only.seconds, 4 * 45 * 60, accuracy: 1)
    }

    func testStopsArrivingOutOfOrderAreSortedFirst() {
        let stops = [
            stop(middletown, hoursIn: 0),
            stop(newark, hoursIn: 1),
            stop(middletown, hoursIn: 2),
        ]
        XCTAssertEqual(TownRollup.of(stops.reversed()), TownRollup.of(stops))
    }

    func testALabelNamesTheTownAndWhatItSitsIn() {
        XCTAssertEqual(middletown.label, "Middletown, DE")
        XCTAssertEqual(TownKey(locality: "Lisbon").label, "Lisbon")
    }
}
