import XCTest
@testable import RoamedCore

final class VisitDetectorTests: XCTestCase {

    private let detector = VisitDetector()
    private let base: Int64 = 1_700_000_000_000

    /// `count` fixes at one spot, `seconds` apart, wandering `jitter` metres about it.
    private func sitting(
        at latitude: Double, _ longitude: Double,
        from start: Int64, count: Int, seconds: Double, jitter: Double = 15
    ) -> [TrackPointRecord] {
        (0..<count).map { index in
            // Alternating either side of the spot, the way a stationary phone actually drifts.
            let offset = (index % 2 == 0 ? jitter : -jitter) / 111_320.0
            return TrackPointRecord(
                timestamp: start + Int64(Double(index) * seconds * 1000.0),
                latitude: latitude + offset,
                longitude: longitude
            )
        }
    }

    /**
     Fixes creeping north a few metres at a time: a queue of traffic, or a very slow walk.

     The thing that makes this hard is that it looks exactly like staying put for as long as you
     only ask how far the fixes are from each other.
     */
    private func crawling(
        from latitude: Double, _ longitude: Double,
        at start: Int64, count: Int, seconds: Double, step: Double,
        speed: Double? = nil
    ) -> [TrackPointRecord] {
        (0..<count).map { index in
            TrackPointRecord(
                timestamp: start + Int64(Double(index) * seconds * 1000.0),
                latitude: latitude + Double(index) * step / 111_320.0,
                longitude: longitude,
                speed: speed
            )
        }
    }

    /// Fixes going round and round one spot - looking for a space, or pacing a shop floor.
    private func circling(
        around latitude: Double, _ longitude: Double,
        at start: Int64, count: Int, seconds: Double, radius: Double, laps: Double,
        speed: Double? = nil
    ) -> [TrackPointRecord] {
        (0..<count).map { index in
            let angle = 2.0 * Double.pi * laps * Double(index) / Double(count)
            return TrackPointRecord(
                timestamp: start + Int64(Double(index) * seconds * 1000.0),
                latitude: latitude + radius * cos(angle) / 111_320.0,
                longitude: longitude
                    + radius * sin(angle) / (111_320.0 * cos(latitude * Double.pi / 180.0)),
                speed: speed
            )
        }
    }

    /// Fixes marching north, which is what driving away looks like.
    private func leaving(
        from latitude: Double, _ longitude: Double,
        at start: Int64, count: Int, seconds: Double, metres: Double = 900
    ) -> [TrackPointRecord] {
        (0..<count).map { index in
            TrackPointRecord(
                timestamp: start + Int64(Double(index) * seconds * 1000.0),
                latitude: latitude + Double(index + 1) * metres / 111_320.0,
                longitude: longitude
            )
        }
    }

    func testNothingRecordedIsNoVisits() {
        let scan = detector.scan([])
        XCTAssertTrue(scan.stays.isEmpty)
        XCTAssertEqual(scan.resumeFrom, 0)
    }

    func testDrivingStraightThroughIsNotAVisit() {
        let scan = detector.scan(leaving(from: 40.0, -76.0, at: base, count: 20, seconds: 25))
        XCTAssertTrue(scan.stays.isEmpty, "a motorway is not a place you went")
    }

    func testStoppingSomewhereLongEnoughIsOneVisit() throws {
        var points = sitting(at: 39.9626, -76.7277, from: base, count: 20, seconds: 120)
        points += leaving(from: 39.9626, -76.7277, at: base + 20 * 120_000, count: 5, seconds: 60)
        let scan = detector.scan(points)

        XCTAssertEqual(scan.stays.count, 1)
        let stay = try XCTUnwrap(scan.stays.first)
        XCTAssertEqual(stay.latitude, 39.9626, accuracy: 1e-3)
        XCTAssertEqual(stay.longitude, -76.7277, accuracy: 1e-6)
        XCTAssertEqual(stay.arrival, base)
        XCTAssertEqual(stay.seconds, 19 * 120, accuracy: 1)
        XCTAssertEqual(stay.fixCount, 20)
    }

    func testPausingAtATrafficLightIsNotAVisit() {
        // Three fixes in the same spot over a minute: stopped, but not arrived.
        var points = sitting(at: 40.0, -76.0, from: base, count: 3, seconds: 20)
        points += leaving(from: 40.0, -76.0, at: base + 60_000, count: 5, seconds: 20)
        XCTAssertTrue(detector.scan(points).stays.isEmpty)
    }

    func testGoingBackCountsAgain() throws {
        let warehouse = (39.4496, -75.7163)
        var points = sitting(at: warehouse.0, warehouse.1, from: base, count: 10, seconds: 60)
        // Away for an hour, somewhere else entirely.
        points += sitting(at: 39.6639, -75.6093, from: base + 3_600_000, count: 10, seconds: 60)
        // Back again.
        points += sitting(at: warehouse.0, warehouse.1, from: base + 7_200_000, count: 10, seconds: 60)
        // And finally away for good, so the last stay is over and can be counted.
        points += leaving(from: warehouse.0, warehouse.1, at: base + 10_800_000, count: 5, seconds: 60)

        let scan = detector.scan(points)
        XCTAssertEqual(scan.stays.count, 3, "two at the warehouse and one in between")
        let atWarehouse = scan.stays.filter {
            Geo.distanceMeters($0.latitude, $0.longitude, warehouse.0, warehouse.1) < 100
        }
        XCTAssertEqual(atWarehouse.count, 2, "the same place twice is two visits")
        XCTAssertLessThan(atWarehouse[0].departure, atWarehouse[1].arrival)
    }

    func testOneWildFixDoesNotSplitAVisitInTwo() throws {
        var points = sitting(at: 40.2732, -76.8867, from: base, count: 8, seconds: 120)
        // A single fix half a kilometre off, then straight back. That is the GPS, not a journey.
        points.append(
            TrackPointRecord(
                timestamp: base + 8 * 120_000,
                latitude: 40.2732 + 500 / 111_320.0,
                longitude: -76.8867
            )
        )
        points += sitting(
            at: 40.2732, -76.8867, from: base + 9 * 120_000, count: 8, seconds: 120
        )
        points += leaving(from: 40.2732, -76.8867, at: base + 18 * 120_000, count: 4, seconds: 60)

        let scan = detector.scan(points)
        XCTAssertEqual(scan.stays.count, 1, "one bad fix is noise, not a departure")
        XCTAssertEqual(try XCTUnwrap(scan.stays.first).fixCount, 16)
    }

    func testTwoFixesAwayInARowIsADeparture() {
        var points = sitting(at: 40.0, -76.0, from: base, count: 8, seconds: 120)
        points += leaving(from: 40.0, -76.0, at: base + 8 * 120_000, count: 2, seconds: 60)
        points += sitting(at: 40.0, -76.0, from: base + 10 * 120_000, count: 8, seconds: 120)
        points += leaving(from: 40.0, -76.0, at: base + 19 * 120_000, count: 4, seconds: 60)

        XCTAssertEqual(detector.scan(points).stays.count, 2)
    }

    /**
     Somewhere you have not left yet cannot be measured, so it is not reported.

     The scan hands back the moment that run began instead, and the next one - with more fixes to
     go on - decides whether it was a visit and how long it lasted.
     */
    func testAVisitStillHappeningIsHeldBackForTheNextScan() {
        let arrival = base + 3_600_000
        var points = leaving(from: 40.0, -76.0, at: base, count: 6, seconds: 60)
        points += sitting(at: 40.2, -76.0, from: arrival, count: 10, seconds: 120)

        let scan = detector.scan(points)
        XCTAssertTrue(scan.stays.isEmpty, "it is not over, so it is not counted")
        XCTAssertEqual(scan.resumeFrom, arrival, "and the next scan starts where it began")
    }

    /**
     A scan never steps past a fix whose outcome it cannot know.

     Proving a departure needs a later fix to prove it with, so the last fix on record is always
     undecided - it could be the first of a stay nobody has seen the end of. Re-reading it next
     time is the price of never losing a visit at the seam between two scans.
     */
    func testAScanNeverStepsPastAFixItCannotYetJudge() throws {
        var points = sitting(at: 40.0, -76.0, from: base, count: 10, seconds: 120)
        points += leaving(from: 40.0, -76.0, at: base + 10 * 120_000, count: 4, seconds: 60)
        let scan = detector.scan(points)
        let last = try XCTUnwrap(points.map(\.timestamp).max())
        XCTAssertEqual(scan.stays.count, 1)
        XCTAssertEqual(scan.resumeFrom, last)
    }

    /// Scanning in two passes finds the same visit once, not zero times and not twice.
    func testAVisitIsNotLostOrDoubledAtTheSeamBetweenScans() {
        var points = sitting(at: 39.9626, -76.7277, from: base, count: 12, seconds: 120)
        points += leaving(from: 39.9626, -76.7277, at: base + 12 * 120_000, count: 5, seconds: 60)

        // Stop the first scan partway through the stay, as a live scan would.
        let partial = Array(points.prefix(7))
        let first = detector.scan(partial)
        XCTAssertTrue(first.stays.isEmpty, "the stay was still going when the fixes ran out")

        let rest = points.filter { $0.timestamp >= first.resumeFrom }
        let second = detector.scan(rest)
        XCTAssertEqual(second.stays.count, 1, "and it is found whole on the next pass")
        XCTAssertEqual(second.stays.first?.arrival, base)
    }

    /**
     A night at home is one visit.

     A phone that is not moving emits almost nothing, so a stay is mostly silence. Treating that
     silence as a departure would turn every night into two visits to your own house.
     */
    func testSilenceInTheMiddleOfAStayIsNotADeparture() throws {
        var points = sitting(at: 39.9, -75.6, from: base, count: 3, seconds: 300)
        // Eight hours asleep, one fix at each end of it.
        points += sitting(at: 39.9, -75.6, from: base + 8 * 3_600_000, count: 3, seconds: 300)
        points += leaving(from: 39.9, -75.6, at: base + 9 * 3_600_000, count: 4, seconds: 60)

        let scan = detector.scan(points)
        XCTAssertEqual(scan.stays.count, 1)
        let stay = try XCTUnwrap(scan.stays.first)
        XCTAssertGreaterThan(stay.seconds, 8 * 3_600, "the whole night, as one visit")
    }

    func testFixesArrivingOutOfOrderAreSortedFirst() {
        var points = sitting(at: 40.0, -76.0, from: base, count: 10, seconds: 120)
        points += leaving(from: 40.0, -76.0, at: base + 10 * 120_000, count: 4, seconds: 60)
        let shuffled = points.reversed().map { $0 }

        XCTAssertEqual(detector.scan(shuffled).stays.count, detector.scan(points).stays.count)
        XCTAssertEqual(detector.scan(shuffled).stays.first, detector.scan(points).stays.first)
    }

    // MARK: - Driven past, not stopped at

    /**
     Sitting in traffic is not arriving somewhere.

     Twelve metres every twenty-five seconds is half a metre a second - slower than walking, and
     well inside any radius you would use to find a stop. Dwell time alone cannot tell it from a
     car park, and because the middle of a run moves with its own fixes, nothing stops it being
     followed down the road for as long as the queue lasts. Left alone it would be filed under
     whichever business the middle of it landed on.
     */
    func testCrawlingInTrafficIsNotAVisit() {
        let points = crawling(from: 39.9626, -76.7277, at: base, count: 40, seconds: 25, step: 12)
        let scan = detector.scan(points)
        XCTAssertTrue(
            scan.stays.isEmpty,
            "seventeen minutes of queueing covered half a kilometre: that is a road, not a place"
        )
    }

    /// The same crawl, but it is the route to somewhere you then actually stop.
    func testAStopAtTheEndOfACrawlIsStillFound() throws {
        var points = crawling(from: 39.9626, -76.7277, at: base, count: 20, seconds: 25, step: 12)
        let arrived = 39.9626 + 19 * 12 / 111_320.0
        points += sitting(at: arrived, -76.7277, from: base + 20 * 25_000, count: 15, seconds: 120)
        points += leaving(from: arrived, -76.7277, at: base + 20 * 25_000 + 15 * 120_000,
                          count: 4, seconds: 60)

        let scan = detector.scan(points)
        XCTAssertEqual(scan.stays.count, 1, "the stop at the end of the queue is where you went")
        let stay = try XCTUnwrap(scan.stays.first)
        XCTAssertLessThan(
            Geo.distanceMeters(stay.latitude, stay.longitude, arrived, -76.7277),
            VisitDetector.defaultMaxDriftMeters,
            "and it is placed near the stop rather than back down the road"
        )
    }

    /**
     Pottering about indoors is a visit, however much ground it covers.

     This is the case the straightness test exists to protect. Somebody walking the aisles of a
     shop for twenty minutes covers far more ground than a queue of traffic does, and the only
     thing telling them apart is that one of them ends up where it started.
     */
    func testPotteringAroundAShopIsAVisit() throws {
        var points = circling(
            around: 40.2732, -76.8867, at: base, count: 20, seconds: 60, radius: 45, laps: 3
        )
        points += leaving(from: 40.2732, -76.8867, at: base + 20 * 60_000, count: 4, seconds: 60)

        let scan = detector.scan(points)
        XCTAssertEqual(scan.stays.count, 1)
        let stay = try XCTUnwrap(scan.stays.first)
        XCTAssertEqual(stay.latitude, 40.2732, accuracy: 1e-3)
    }

    /**
     A phone that says it is doing seven miles an hour is in a vehicle, not in a shop.

     Geometry alone cannot separate circling a car park for a space from walking round a shop: both
     cover ground and both end where they began. Where CoreLocation reported a speed it is worth
     believing, and where it did not - which is most of the time indoors, and always in an imported
     GPX - the question simply is not asked.
     */
    func testCirclingAtDrivingSpeedIsNotAVisit() {
        let loops = { (speed: Double?) -> [TrackPointRecord] in
            var points = self.circling(
                around: 40.0, -76.0, at: self.base, count: 20, seconds: 25, radius: 40, laps: 2,
                speed: speed
            )
            points += self.leaving(from: 40.0, -76.0, at: self.base + 20 * 25_000, count: 4, seconds: 60)
            return points
        }

        XCTAssertTrue(
            detector.scan(loops(4.0)).stays.isEmpty,
            "still looking for a space is not having parked"
        )
        XCTAssertEqual(
            detector.scan(loops(nil)).stays.count, 1,
            "but with no speeds to go on, being there for eight minutes is being there"
        )
    }

    /// A stay cannot be stretched down a road for ever, however gently the fixes lead it there.
    func testAStayCannotWanderBeyondItsDriftLimit() {
        let points = crawling(from: 39.0, -76.0, at: base, count: 60, seconds: 25, step: 8)
        for stay in detector.scan(points).stays {
            XCTAssertLessThanOrEqual(
                Geo.distanceMeters(stay.latitude, stay.longitude, 39.0, -76.0),
                60 * 8.0,
                "no stay may claim ground the fixes never settled on"
            )
        }
    }

    func testTheDwellThresholdIsHonoured() {
        let brief = VisitDetector(radiusMeters: 120, minimumSeconds: 60)
        var points = sitting(at: 40.0, -76.0, from: base, count: 4, seconds: 30)
        points += leaving(from: 40.0, -76.0, at: base + 120_000, count: 4, seconds: 30)

        XCTAssertEqual(brief.scan(points).stays.count, 1, "ninety seconds clears a one-minute bar")
        XCTAssertTrue(detector.scan(points).stays.isEmpty, "but not the five-minute default")
    }
}
