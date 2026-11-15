import XCTest
@testable import RoamedCore

final class DayPathTests: XCTestCase {

    /// Fixes `seconds` apart, each `metres` further north, starting from a round time.
    private func track(
        from start: Int64 = 1_700_000_000_000,
        count: Int,
        seconds: Double,
        metres: Double,
        latitude: Double = 40.0,
        longitude: Double = -76.0
    ) -> [TrackPointRecord] {
        (0..<count).map { index in
            TrackPointRecord(
                timestamp: start + Int64(Double(index) * seconds * 1000.0),
                latitude: latitude + Double(index) * metres / 111_320.0,
                longitude: longitude
            )
        }
    }

    func testAnEmptyDayHasNothingToPlay() {
        let day = DayPath(points: [])
        XCTAssertTrue(day.isEmpty)
        XCTAssertNil(day.cursor(atPlaybackSecond: 0))
        XCTAssertNil(day.bounds())
        XCTAssertEqual(day.playbackSeconds, 0)
    }

    func testAnUnbrokenDriveIsOneLegWithNoGaps() {
        let day = DayPath(points: track(count: 20, seconds: 25, metres: 700))
        XCTAssertEqual(day.legs.count, 1)
        XCTAssertTrue(day.gaps.isEmpty)
        XCTAssertEqual(day.playbackSeconds, 19 * 25, accuracy: 0.001)
        XCTAssertEqual(day.distanceMeters, 19 * 700, accuracy: 50)
    }

    /**
     The animation breaks exactly where the fog does.

     Playback draws a line only where ``isOneLeg(_:_:)`` says the ground may be uncovered. If the
     two ever disagreed the replay would show a route across ground the map had left fogged.
     */
    func testThePathBreaksWhereTheFogWouldRefuseToFillIn() {
        var points = track(count: 5, seconds: 25, metres: 700)
        let last = points[points.count - 1]
        // Half an hour later and eleven km away: near enough, far too long ago.
        points.append(
            TrackPointRecord(
                timestamp: last.timestamp + 1_800_000,
                latitude: last.latitude + 11_000 / 111_320.0,
                longitude: last.longitude
            )
        )
        let day = DayPath(points: points)
        XCTAssertEqual(day.legs.count, 2)
        XCTAssertEqual(day.gaps.count, 1)
        XCTAssertFalse(isOneLeg(day.gaps[0].distanceMeters, day.gaps[0].seconds))
    }

    func testStandingStillIsAPauseRatherThanAMissingRoute() {
        var points = track(count: 4, seconds: 25, metres: 300)
        let last = points[points.count - 1]
        // Three hours parked, thirty metres of GPS wander to show for it.
        points.append(
            TrackPointRecord(
                timestamp: last.timestamp + 3 * 3_600_000,
                latitude: last.latitude + 30 / 111_320.0,
                longitude: last.longitude
            )
        )
        let day = DayPath(points: points)
        XCTAssertEqual(day.gaps.count, 1)
        XCTAssertTrue(day.gaps[0].isStationary, "thirty metres is not a journey")
        XCTAssertTrue(day.fillableGaps.isEmpty, "and nothing there is worth offering to fill")
    }

    func testAFlightShapedGapIsRecognisedAsOne() {
        let departure = TrackPointRecord(timestamp: 1_700_000_000_000, latitude: 51.47, longitude: -0.45)
        let arrival = TrackPointRecord(
            timestamp: 1_700_000_000_000 + Int64(11 * 3_600 * 1000),
            latitude: 34.05, longitude: -118.24
        )
        let day = DayPath(points: [departure, arrival])
        XCTAssertEqual(day.gaps.count, 1)
        XCTAssertTrue(day.gaps[0].looksFlown)
        XCTAssertFalse(day.gaps[0].isStationary)
        XCTAssertEqual(day.fillableGaps.count, 1)
    }

    func testGapsCostNoTimeSoADayIsNotMostlyWaiting() {
        var points = track(count: 3, seconds: 20, metres: 400)
        let last = points[points.count - 1]
        // Eight hours at a desk, then another short drive.
        points += track(
            from: last.timestamp + 8 * 3_600_000,
            count: 3, seconds: 20, metres: 400,
            latitude: 41.0
        )
        let day = DayPath(points: points)
        XCTAssertEqual(day.legs.count, 2)
        // Two legs of forty recorded seconds each; the eight hours between them are a cut.
        XCTAssertEqual(day.playbackSeconds, 80, accuracy: 0.001)
    }

    func testTheCursorWalksTheLegAndReportsTheClockItIsReplaying() throws {
        let points = track(count: 5, seconds: 100, metres: 1_000)
        let day = DayPath(points: points)

        let atStart = try XCTUnwrap(day.cursor(atPlaybackSecond: 0))
        XCTAssertEqual(atStart.legIndex, 0)
        XCTAssertEqual(atStart.pointIndex, 0)
        XCTAssertEqual(atStart.latitude, points[0].latitude, accuracy: 1e-9)
        XCTAssertEqual(atStart.timestamp, points[0].timestamp)

        // Halfway between the second and third fix.
        let midway = try XCTUnwrap(day.cursor(atPlaybackSecond: 150))
        XCTAssertEqual(midway.pointIndex, 1)
        XCTAssertEqual(
            midway.latitude, (points[1].latitude + points[2].latitude) / 2, accuracy: 1e-6
        )
        XCTAssertEqual(midway.timestamp, points[0].timestamp + 150_000)
    }

    func testScrubbingPastEitherEndParksRatherThanBlanks() throws {
        let points = track(count: 4, seconds: 30, metres: 500)
        let day = DayPath(points: points)

        let before = try XCTUnwrap(day.cursor(atPlaybackSecond: -500))
        XCTAssertEqual(before.latitude, points[0].latitude, accuracy: 1e-9)

        let after = try XCTUnwrap(day.cursor(atPlaybackSecond: day.playbackSeconds + 500))
        XCTAssertEqual(after.latitude, points[points.count - 1].latitude, accuracy: 1e-9)
        XCTAssertEqual(after.legIndex, day.legs.count - 1)
    }

    func testTheCursorCrossesFromOneLegToTheNext() throws {
        var points = track(count: 3, seconds: 50, metres: 600)
        let last = points[points.count - 1]
        points += track(
            from: last.timestamp + 4 * 3_600_000,
            count: 3, seconds: 50, metres: 600,
            latitude: 42.0
        )
        let day = DayPath(points: points)
        XCTAssertEqual(day.legs.count, 2)

        let firstLeg = try XCTUnwrap(day.cursor(atPlaybackSecond: 50))
        XCTAssertEqual(firstLeg.legIndex, 0)

        let secondLeg = try XCTUnwrap(day.cursor(atPlaybackSecond: 120))
        XCTAssertEqual(secondLeg.legIndex, 1, "past the first leg's hundred seconds")
        XCTAssertEqual(secondLeg.latitude, 42.0, accuracy: 0.01)
    }

    func testASingleFixStillGetsLongEnoughOnScreenToSee() throws {
        let lone = TrackPointRecord(timestamp: 1_700_000_000_000, latitude: 39.9, longitude: -76.7)
        var points = [lone]
        points += track(from: lone.timestamp + 5 * 3_600_000, count: 4, seconds: 30, metres: 500)
        let day = DayPath(points: points)

        XCTAssertEqual(day.legs.count, 2)
        XCTAssertEqual(day.legs[0].seconds, 0, "one fix lasts no time at all")
        XCTAssertGreaterThanOrEqual(
            day.playbackSeconds, 90 + DayPath.minimumLegSeconds,
            "but it is still given a moment on the timeline"
        )
        let onTheLoneFix = try XCTUnwrap(day.cursor(atPlaybackSecond: 0.5))
        XCTAssertEqual(onTheLoneFix.legIndex, 0)
        XCTAssertEqual(onTheLoneFix.latitude, lone.latitude, accuracy: 1e-9)
    }

    func testTheDayFitsInsideTheBoxItReports() throws {
        let points = track(count: 10, seconds: 40, metres: 900)
        let day = DayPath(points: points)
        let bounds = try XCTUnwrap(day.bounds())
        for point in points {
            XCTAssertTrue(point.latitude >= bounds.south && point.latitude <= bounds.north)
            XCTAssertTrue(point.longitude >= bounds.west && point.longitude <= bounds.east)
        }
    }

    func testFixesArrivingOutOfOrderAreSortedBeforeAnythingIsDecided() {
        let ordered = track(count: 6, seconds: 25, metres: 600)
        let shuffled = [ordered[3], ordered[0], ordered[5], ordered[1], ordered[4], ordered[2]]
        let day = DayPath(points: shuffled)
        XCTAssertEqual(day.legs.count, 1, "shuffling must not invent gaps")
        XCTAssertEqual(day.legs[0].points.map(\.timestamp), ordered.map(\.timestamp))
    }
}
