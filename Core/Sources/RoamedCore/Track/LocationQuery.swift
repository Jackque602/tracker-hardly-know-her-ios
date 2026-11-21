import Foundation

/// What somebody typed into a "where?" box, once it is clear which kind of thing it is.
public enum LocationQuery: Equatable, Sendable {
    /// Already a point on the globe; nothing needs looking up.
    case coordinate(latitude: Double, longitude: Double)
    /// Words. Somebody with a map will have to turn these into a point.
    case address(String)
}

public struct LocationQueryError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var localizedDescription: String { message }
}

/**
 Reads a typed place.

 Deliberately stricter than the importers' coordinate parser, which hunts for anything
 coordinate-shaped anywhere in a string because that is what reading somebody else's export
 requires. Here the whole box has to be a coordinate pair or it is an address - otherwise
 "Apt 2, 3 Main Street" parses as two degrees north, three degrees east, which is in the Gulf of
 Guinea, and the first anyone would know of it is a stripe uncovered off the coast of Ghana.
 */
public enum LocationQueryParser {

    private static let coordinatePair = try! NSRegularExpression(
        pattern: #"""
        ^\s*(?:geo:)?\s*([+-]?\d+(?:\.\d+)?)\s*°?\s*([NSns])?\s*[,;]\s*([+-]?\d+(?:\.\d+)?)\s*°?\s*([EWew])?\s*$
        """#
    )

    public static func parse(_ raw: String) throws -> LocationQuery {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LocationQueryError("Type an address, or a latitude and longitude.")
        }
        guard let pair = match(trimmed) else { return .address(trimmed) }

        let latitude = try signed(pair.latitude, hemisphere: pair.latitudeLetter, negative: "S")
        let longitude = try signed(pair.longitude, hemisphere: pair.longitudeLetter, negative: "W")
        guard latitude >= -90, latitude <= 90, longitude >= -180, longitude <= 180 else {
            throw LocationQueryError(
                "A latitude runs from -90 to 90 and a longitude from -180 to 180."
            )
        }
        return .coordinate(latitude: latitude, longitude: longitude)
    }

    /// True when the text is a coordinate pair rather than something to look up.
    public static func isCoordinate(_ raw: String) -> Bool {
        (try? parse(raw)).map { if case .coordinate = $0 { return true } else { return false } }
            ?? false
    }

    private static func signed(
        _ value: Double, hemisphere: String?, negative: String
    ) throws -> Double {
        guard let hemisphere, !hemisphere.isEmpty else { return value }
        guard value >= 0 else {
            throw LocationQueryError("Use either a minus sign or a compass letter, not both.")
        }
        return hemisphere.uppercased() == negative ? -value : value
    }

    private static func match(
        _ text: String
    ) -> (latitude: Double, latitudeLetter: String?, longitude: Double, longitudeLetter: String?)? {
        let range = NSRange(text.startIndex..., in: text)
        guard let found = coordinatePair.firstMatch(in: text, range: range),
              let latitude = capture(found, 1, in: text).flatMap({ Double($0) }),
              let longitude = capture(found, 3, in: text).flatMap({ Double($0) })
        else { return nil }
        return (latitude, capture(found, 2, in: text), longitude, capture(found, 4, in: text))
    }

    private static func capture(
        _ match: NSTextCheckingResult, _ index: Int, in text: String
    ) -> String? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound, let swift = Range(range, in: text) else { return nil }
        return String(text[swift])
    }
}
