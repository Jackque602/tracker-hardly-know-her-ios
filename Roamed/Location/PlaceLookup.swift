import CoreLocation
import Foundation
import MapKit
import RoamedCore

/// A place that has been pinned down, and what to call it when showing the user what was found.
struct ResolvedPlace: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    /// What the lookup actually matched, so a typo is obvious before anything is uncovered.
    let label: String

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    func point(at timestamp: Int64) -> TrackPointRecord {
        TrackPointRecord(timestamp: timestamp, latitude: latitude, longitude: longitude)
    }
}

/**
 An error as a sentence a person can read.

 Ours already are; Foundation's need asking, and asking an arbitrary `Error` for
 `localizedDescription` through the existential gives "The operation couldn't be completed",
 which tells nobody anything.
 */
func describeError(_ error: Error) -> String {
    if let lookup = error as? LookupError { return lookup.message }
    if let query = error as? LocationQueryError { return query.message }
    if let movie = error as? MovieError { return movie.message }
    return (error as NSError).localizedDescription
}

struct LookupError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
    var localizedDescription: String { message }
}

/**
 Turning what somebody typed into somewhere on the map, and finding the roads between two of them.

 Both halves need the network and Apple's services, which is why they live here rather than in
 `RoamedCore` - the parsing that decides *which* kind of thing was typed is in there, and tested.
 */
@MainActor
enum PlaceLookup {

    /// A point, either because it was typed as one or because the geocoder found it.
    static func resolve(_ text: String) async throws -> ResolvedPlace {
        switch try LocationQueryParser.parse(text) {
        case .coordinate(let latitude, let longitude):
            return ResolvedPlace(
                latitude: latitude,
                longitude: longitude,
                label: PlaceLookup.format(latitude: latitude, longitude: longitude)
            )
        case .address(let address):
            return try await geocode(address)
        }
    }

    private static func geocode(_ address: String) async throws -> ResolvedPlace {
        let placemarks: [CLPlacemark]
        do {
            placemarks = try await CLGeocoder().geocodeAddressString(address)
        } catch {
            let failure = error as NSError
            if failure.domain == kCLErrorDomain,
               failure.code == CLError.Code.geocodeFoundNoResult.rawValue {
                throw LookupError("Nothing found for “\(address)”.")
            }
            throw LookupError(
                "Could not look “\(address)” up: \(failure.localizedDescription)"
            )
        }
        guard let placemark = placemarks.first, let location = placemark.location else {
            throw LookupError("Nothing found for “\(address)”.")
        }
        return ResolvedPlace(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            label: describe(placemark) ?? address
        )
    }

    /// The most recognisable name the geocoder gave back, narrowest part first.
    private static func describe(_ placemark: CLPlacemark) -> String? {
        let parts = [
            placemark.name,
            placemark.locality,
            placemark.administrativeArea,
            placemark.country,
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        // The geocoder often repeats itself - "York, York, Pennsylvania" - so collapse runs.
        var seen = Set<String>()
        let unique = parts.filter { seen.insert($0).inserted }
        return unique.isEmpty ? nil : unique.prefix(3).joined(separator: ", ")
    }

    static func format(latitude: Double, longitude: Double) -> String {
        String(format: "%.5f, %.5f", latitude, longitude)
    }

    /**
     The driving route between two points, as the maps service works it out.

     Needs a connection, and will not route across an ocean: a transatlantic pair comes back as a
     failure rather than a nonsense road, which is the right answer, because a flight is the
     straight line and that is the other option everywhere this is offered.
     */
    static func drivingRoute(
        from: CLLocationCoordinate2D, to: CLLocationCoordinate2D
    ) async throws -> [CLLocationCoordinate2D] {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
        request.transportType = .automobile
        request.requestsAlternateRoutes = false

        let response: MKDirections.Response
        do {
            response = try await MKDirections(request: request).calculate()
        } catch {
            throw LookupError(
                "No driving route between those two: \((error as NSError).localizedDescription)"
            )
        }
        guard let route = response.routes.first else {
            throw LookupError("No road route between those two points.")
        }
        let coordinates = route.polyline.coordinateList()
        guard coordinates.count >= 2 else {
            throw LookupError("The route came back empty.")
        }
        return coordinates
    }

    /**
     Spreads a route's points evenly across a window of time.

     The shape is real and the timing is not - the maps service has no idea when you drove it -
     so the stamps only exist to date the squares somewhere sensible, which matters because the
     year a cell was first seen is what the per-year figures are built from.
     */
    static func stamp(
        _ coordinates: [CLLocationCoordinate2D], from: Int64, to: Int64
    ) -> [TrackPointRecord] {
        let span = Double(to - from)
        return coordinates.enumerated().map { index, coordinate in
            let fraction = coordinates.count > 1
                ? Double(index) / Double(coordinates.count - 1)
                : 0
            return TrackPointRecord(
                timestamp: from + Int64(span * fraction),
                latitude: coordinate.latitude,
                longitude: coordinate.longitude
            )
        }
    }
}

extension MKPolyline {
    /// MapKit hands its points out only by copying them into a buffer you provide.
    func coordinateList() -> [CLLocationCoordinate2D] {
        var coordinates = [CLLocationCoordinate2D](
            repeating: CLLocationCoordinate2D(), count: pointCount
        )
        getCoordinates(&coordinates, range: NSRange(location: 0, length: pointCount))
        return coordinates
    }
}
