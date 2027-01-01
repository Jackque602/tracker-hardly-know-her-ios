import XCTest
@testable import RoamedCore

final class FogHistoryTests: XCTestCase {

    private let day: Int64 = 24 * 60 * 60 * 1000
    private let base: Int64 = 1_700_000_000_000

    /// One square per day, marching east so every key is distinct.
    private func aDayApart(_ count: Int, flownEvery: Int? = nil) -> [TimedCell] {
        (0..<count).map { index in
            TimedCell(
                key: CellKey.pack(10_000 + index, 50_000),
                firstSeen: base + Int64(index) * day,
                flown: flownEvery.map { index % $0 == 0 } ?? false
            )
        }
    }

    func testNothingUncoveredIsAnEmptyHistory() {
        let history = FogHistory(cells: [])
        XCTAssertTrue(history.isEmpty)
        XCTAssertEqual(history.index.size, 0)
        XCTAssertEqual(history.shownCount, 0)
        XCTAssertEqual(history.start, 0)
        XCTAssertEqual(history.end, 0)
    }

    /// Opening the time machine must not change what the map is showing.
    func testItStartsAtTheEndWithEverythingShowing() {
        let history = FogHistory(cells: aDayApart(10))
        XCTAssertEqual(history.index.size, 10)
        XCTAssertEqual(history.shownTime, history.end)
        XCTAssertEqual(history.end, base + 9 * day)
    }

    func testWindingBackHidesWhatHadNotHappenedYet() {
        let history = FogHistory(cells: aDayApart(10))
        history.show(asOf: base + 4 * day)
        XCTAssertEqual(history.index.size, 5, "five days in, five squares")
        history.show(asOf: base - 1)
        XCTAssertEqual(history.index.size, 0, "before the first one, none")
    }

    func testWindingForwardBringsThemBack() {
        let history = FogHistory(cells: aDayApart(10))
        history.show(asOf: base)
        XCTAssertEqual(history.index.size, 1)
        history.show(asOf: base + 9 * day)
        XCTAssertEqual(history.index.size, 10)
    }

    /// The day a square was uncovered counts as uncovered, not as the day before.
    func testTheBoundaryIsInclusive() {
        let history = FogHistory(cells: aDayApart(3))
        history.show(asOf: base + day)
        XCTAssertEqual(history.index.size, 2)
        history.show(asOf: base + day - 1)
        XCTAssertEqual(history.index.size, 1)
    }

    /// Scrubbing back and forth must land on exactly the same fog, not a drifting approximation.
    func testScrubbingAboutLandsWhereItStarted() {
        let history = FogHistory(cells: aDayApart(40))
        let wanted = history.index.snapshotKeys().sorted()

        for moment in [base + 3 * day, base + 30 * day, base - day, base + 17 * day, base + 39 * day] {
            history.show(asOf: moment)
        }
        XCTAssertEqual(history.index.snapshotKeys().sorted(), wanted)
        XCTAssertEqual(history.index.size, 40)
    }

    func testTheSameMomentTwiceChangesNothing() {
        let history = FogHistory(cells: aDayApart(20))
        history.show(asOf: base + 5 * day)
        let version = history.index.version
        history.show(asOf: base + 5 * day)
        XCTAssertEqual(history.index.version, version, "no work, so nothing to redraw")
    }

    func testAreaShrinksAsTimeWindsBack() {
        let history = FogHistory(cells: aDayApart(10))
        let whole = history.shownAreaSquareMeters
        history.show(asOf: base + 4 * day)
        XCTAssertLessThan(history.shownAreaSquareMeters, whole)
        XCTAssertGreaterThan(history.shownAreaSquareMeters, 0)
        history.show(asOf: base - 1)
        XCTAssertEqual(history.shownAreaSquareMeters, 0, accuracy: 1e-9)
    }

    /// The flown-over tint has to wind back with the fog, or blue spills where there is no hole.
    func testFlownSquaresWindBackTogetherWithTheRest() {
        let history = FogHistory(cells: aDayApart(10, flownEvery: 2))
        XCTAssertEqual(history.airIndex.size, 5)
        history.show(asOf: base + 3 * day)
        XCTAssertEqual(history.index.size, 4)
        XCTAssertEqual(history.airIndex.size, 2, "days 0 and 2 of the four showing were flown")
        history.show(asOf: base - 1)
        XCTAssertEqual(history.airIndex.size, 0)
    }

    /**
     Squares nobody can date are shown at every moment, because there is no moment to show them at.

     An import whose file carried no timestamps is real ground that was really crossed; hiding it
     until some arbitrary point would be a worse lie than showing it throughout.
     */
    func testUndatedSquaresAreShownThroughout() {
        let undated = TimedCell(key: CellKey.pack(1, 1), firstSeen: 0)
        let history = FogHistory(cells: aDayApart(5) + [undated])

        XCTAssertEqual(history.undatedCount, 1)
        XCTAssertEqual(history.index.size, 6)
        history.show(asOf: base - 10 * day)
        XCTAssertEqual(history.index.size, 1, "only the undated one is left")
        XCTAssertTrue(history.index.contains(CellKey.pack(1, 1)))
        XCTAssertEqual(history.shownCount, 1)
    }

    func testTheRangeIgnoresUndatedSquares() {
        let history = FogHistory(cells: aDayApart(5) + [TimedCell(key: CellKey.pack(1, 1), firstSeen: 0)])
        XCTAssertEqual(history.start, base, "not 1970")
        XCTAssertEqual(history.end, base + 4 * day)
    }

    func testCellsArrivingOutOfOrderAreSortedFirst() {
        let history = FogHistory(cells: aDayApart(10).reversed())
        history.show(asOf: base + 2 * day)
        XCTAssertEqual(history.index.size, 3)
        XCTAssertEqual(history.start, base)
    }

    /// Two squares uncovered in the same instant appear together, not one step apart.
    func testSquaresSharingAMomentAppearTogether() {
        let cells = (0..<4).map { TimedCell(key: CellKey.pack($0, 7), firstSeen: base) }
        let history = FogHistory(cells: cells)
        history.show(asOf: base - 1)
        XCTAssertEqual(history.index.size, 0)
        history.show(asOf: base)
        XCTAssertEqual(history.index.size, 4)
    }

    func testDatedCountAgreesWithWhatIsShown() {
        let history = FogHistory(cells: aDayApart(30))
        for step in [0, 1, 9, 15, 29] {
            let moment = base + Int64(step) * day
            history.show(asOf: moment)
            XCTAssertEqual(history.datedCount(asOf: moment), step + 1)
            XCTAssertEqual(history.index.size, step + 1)
        }
    }

    func testTheBinarySearchAgreesWithCountingByHand() {
        let cells = aDayApart(50)
        for step in -2...51 {
            let moment = base + Int64(step) * day
            XCTAssertEqual(
                FogHistory.countAtOrBefore(cells, moment),
                cells.filter { $0.firstSeen <= moment }.count,
                "at step \(step)"
            )
        }
    }
}
