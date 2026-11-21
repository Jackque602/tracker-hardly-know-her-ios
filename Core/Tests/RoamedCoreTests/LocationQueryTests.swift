import XCTest
@testable import RoamedCore

final class LocationQueryTests: XCTestCase {

    private func coordinate(
        _ text: String, file: StaticString = #filePath, line: UInt = #line
    ) throws -> (Double, Double) {
        let parsed = try LocationQueryParser.parse(text)
        guard case .coordinate(let latitude, let longitude) = parsed else {
            XCTFail("\(text) parsed as \(parsed), not a coordinate", file: file, line: line)
            return (.nan, .nan)
        }
        return (latitude, longitude)
    }

    func testPlainDecimalPairsAreRead() throws {
        for text in ["39.9626, -76.7277", "39.9626,-76.7277", "  39.9626 , -76.7277  "] {
            let (latitude, longitude) = try coordinate(text)
            XCTAssertEqual(latitude, 39.9626, accuracy: 1e-9, text)
            XCTAssertEqual(longitude, -76.7277, accuracy: 1e-9, text)
        }
    }

    func testTheShapesPeopleActuallyPasteAreRead() throws {
        let forms = [
            "geo:39.9626,-76.7277",
            "39.9626° , -76.7277°",
            "39.9626 N, 76.7277 W",
            "39.9626°N, 76.7277°W",
            "39.9626; -76.7277",
        ]
        for text in forms {
            let (latitude, longitude) = try coordinate(text)
            XCTAssertEqual(latitude, 39.9626, accuracy: 1e-6, text)
            XCTAssertEqual(longitude, -76.7277, accuracy: 1e-6, text)
        }
    }

    func testCompassLettersPointTheRightWay() throws {
        let (south, east) = try coordinate("33.8688 S, 151.2093 E")
        XCTAssertEqual(south, -33.8688, accuracy: 1e-9)
        XCTAssertEqual(east, 151.2093, accuracy: 1e-9)
    }

    /**
     The reason this parser exists rather than the importers' one.

     That one hunts for anything coordinate-shaped anywhere in a string, which is what reading
     somebody else's export needs. Turned on a typed address it finds "2, 3" in a flat number and
     uncovers a stripe in the Gulf of Guinea.
     */
    func testAnAddressWithNumbersInItIsStillAnAddress() throws {
        let addresses = [
            "Apt 2, 3 Main Street",
            "221B Baker Street, London",
            "10 Downing Street",
            "1600 Pennsylvania Avenue NW, Washington, DC 20500",
            "York, PA",
        ]
        for text in addresses {
            XCTAssertEqual(
                try LocationQueryParser.parse(text), .address(text),
                "\(text) should have been left for the geocoder"
            )
            XCTAssertFalse(LocationQueryParser.isCoordinate(text))
        }
    }

    func testSurroundingWhitespaceIsTrimmedFromAnAddress() throws {
        XCTAssertEqual(
            try LocationQueryParser.parse("  Harrisburg, PA \n"), .address("Harrisburg, PA")
        )
    }

    func testAnEmptyBoxSaysWhatToPutInIt() {
        for text in ["", "   ", "\n\t"] {
            XCTAssertThrowsError(try LocationQueryParser.parse(text)) { error in
                XCTAssertTrue(
                    "\(error)".contains("Type an address"), "got \(error)"
                )
            }
        }
    }

    func testCoordinatesOffTheGlobeAreRefusedRatherThanGeocoded() {
        for text in ["91, 0", "-90.5, 12", "40, 200", "40, -181"] {
            XCTAssertThrowsError(try LocationQueryParser.parse(text), text) { error in
                XCTAssertTrue("\(error)".contains("latitude runs from"), "got \(error)")
            }
        }
    }

    func testASignAndACompassLetterTogetherAreContradictory() {
        XCTAssertThrowsError(try LocationQueryParser.parse("-39.9626 N, 76.7277 W")) { error in
            XCTAssertTrue("\(error)".contains("minus sign"), "got \(error)")
        }
    }

    func testTheEdgesOfTheGlobeAreStillOnIt() throws {
        let (northPole, _) = try coordinate("90, 0")
        XCTAssertEqual(northPole, 90, accuracy: 1e-9)
        let (_, antimeridian) = try coordinate("0, 180")
        XCTAssertEqual(antimeridian, 180, accuracy: 1e-9)
        let (_, westEdge) = try coordinate("0, -180")
        XCTAssertEqual(westEdge, -180, accuracy: 1e-9)
    }

    func testIsCoordinateAgreesWithTheParser() {
        XCTAssertTrue(LocationQueryParser.isCoordinate("51.5074, -0.1278"))
        XCTAssertFalse(LocationQueryParser.isCoordinate("London"))
        XCTAssertFalse(LocationQueryParser.isCoordinate(""), "nothing is not a coordinate")
        XCTAssertFalse(LocationQueryParser.isCoordinate("91, 0"), "nor is somewhere off the globe")
    }
}
