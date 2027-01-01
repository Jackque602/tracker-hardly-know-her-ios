import Foundation
import Combine
import RoamedCore

/// A single GPS fix, stripped of CoreLocation types so the pipeline stays testable.
struct Fix: Equatable, Sendable {
    let timestamp: Int64
    let latitude: Double
    let longitude: Double
    let accuracy: Double?
    let altitude: Double?
    let speed: Double?
}

/// What the map needs to know, recomputed whenever the fog changes.
struct FogState: Equatable, Sendable {
    var loaded = false
    var version: Int64 = 0
    var cellCount = 0
    var areaSquareMeters = 0.0
    var lastFix: Fix?
}

/// What an import of someone else's track file actually added.
struct TrackImportResult: Sendable {
    let trackCount: Int
    let pointCount: Int
    let newCells: Int
}

/**
 A thread-safe box around the one value the map and the stats screen watch.

 `CurrentValueSubject` is safe to write from any thread, but Combine was written before Swift
 concurrency and carries no `Sendable` conformance, so the actor below could not otherwise hand one
 out. Vouching for it here, once and with a reason, beats scattering the compiler's objection.
 */
final class FogStateStream: @unchecked Sendable {

    private let subject = CurrentValueSubject<FogState, Never>(FogState())

    var value: FogState {
        get { subject.value }
        set { subject.value = newValue }
    }

    var publisher: AnyPublisher<FogState, Never> { subject.eraseToAnyPublisher() }
}

/**
 How to fill a hole the tracker left in a day.

 Both are the user asserting something the app did not see, which is why neither happens on its
 own. The fog's whole position is that it will not invent a route between two fixes; being told
 by the person who was there is different in kind from guessing.
 */
enum GapFill: Sendable {
    /// A great circle, the way a flight actually goes. Recorded as flown, and tinted as such.
    case straightLine
    /// A road route worked out by the maps service. Recorded as travelled, like any drive.
    case roads([TrackPointRecord])
}

enum RecordOutcome: Sendable {
    /// The fix was too vague to trust.
    case rejected(reason: String)
    case recorded(newCells: Int, distanceMeters: Double)
}

struct ExplorationSummary: Sendable {
    var cellCount = 0
    var areaSquareMeters = 0.0
    /// Of `areaSquareMeters`, the part only ever flown over.
    var flownSquareMeters = 0.0
    var percentOfSurface = 0.0
    var percentOfLand = 0.0
    var totalDistanceMeters = 0.0
    var distanceThisYearMeters = 0.0
    var activeDays = 0
    var firstDate: String?
    var countryCount = 0
    var places: [VisitedPlaceRow] = []
    var newCellsPerYear: [YearCount] = []
    var recentDays: [DailyStatRow] = []
    /// New squares per day, newest first, over the window the stats screen shows.
    var discoveryByDay: [DayDiscovery] = []

    /// How much new ground today has turned up so far. Zero on a day that has broken none.
    var today: DayDiscovery {
        let date = LocalDate.today()
        return discoveryByDay.first { $0.date == date }
            ?? DayDiscovery(date: date, newCells: 0, areaSquareMeters: 0)
    }
    var rawFixCount = 0
}

/**
 The single place where "a GPS fix arrived" turns into "more of the world is uncovered".

 Holds the authoritative in-memory ``ExploredIndex`` and keeps the database in step with it. An
 actor rather than a lock: fixes arrive from CoreLocation while the map reads the index and the
 stats screen recomputes, and serialising every mutation through one place is what keeps the two
 indexes and the database telling the same story. The indexes themselves are thread-safe and
 handed out directly, because the map overlay reads them sixty times a second and must not have to
 wait on an import.
 */
actor ExplorationRepository {

    nonisolated let index = ExploredIndex()

    /**
     The subset of ``index`` that has only ever been flown over.

     A separate index rather than a flag on each cell, because everything that reads the fog - the
     overlay's viewport query, the running area, the fit-to-explored box - already works on an
     ExploredIndex, and a second one gets all of that for free. Flown cells live in both: the map
     still uncovers them, this just knows which ones to tint.
     */
    nonisolated let airIndex = ExploredIndex()

    /// The map and the stats screen watch this rather than polling the indexes.
    nonisolated let state = FogStateStream()

    private let database: RoamedDatabase
    private let fog = FogEngine()
    private let clock: @Sendable () -> Int64

    /// The last fix used as the anchor for distance and for joining up the trail.
    private var anchor: Fix?

    init(database: RoamedDatabase, clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.database = database
        self.clock = clock
    }

    /// Loads the stored fog into memory. Safe to call more than once.
    func load() async {
        if state.value.loaded { return }
        do {
            let cells = try database.loadAllCells()
            index.addAll(cells.map { CellKey.pack($0.x, $0.y) })
            airIndex.addAll(
                cells.filter { $0.source == CellSource.air.id }.map { CellKey.pack($0.x, $0.y) }
            )
        } catch {
            RoamedLog.warn("could not read the stored fog", error)
        }
        publish()
    }

    func recordFix(_ fix: Fix, settings: RoamedSettings) -> RecordOutcome {
        if let accuracy = fix.accuracy, accuracy > Double(settings.maxAccuracyMeters) {
            return .rejected(reason: "accuracy \(Int(accuracy)) m")
        }

        let previous = anchor
        var distance = 0.0
        var joinToPrevious = false
        var flew = false

        if let previous {
            let moved = Geo.distanceMeters(
                previous.latitude, previous.longitude, fix.latitude, fix.longitude
            )
            let elapsedSeconds = Double(fix.timestamp - previous.timestamp) / 1000.0
            if isImplausibleJump(moved, elapsedSeconds) {
                // Teleport: reveal where we are, but do not join a line to where we were.
            } else if settings.uncoverFlightPaths && isFlight(moved, elapsedSeconds) {
                distance = moved
                flew = true
            } else if moved < jitterThreshold(fix.accuracy) {
                // Standing still. Keep the old anchor so GPS noise cannot fake a walk.
                return recordStationary(fix, settings: settings)
            } else {
                distance = moved
                joinToPrevious = settings.connectTheDots && isOneLeg(moved, elapsedSeconds)
            }
        }

        let radius = Double(settings.revealRadiusMeters)
        var cells = Set<CellKeyValue>()
        if flew, let previous {
            fog.cellsAlongFlight(
                previous.latitude, previous.longitude, fix.latitude, fix.longitude,
                radiusMeters: radius, into: &cells
            )
        } else if joinToPrevious, let previous {
            fog.cellsAlongSegment(
                previous.latitude, previous.longitude, fix.latitude, fix.longitude,
                radiusMeters: radius, into: &cells
            )
        } else {
            fog.cellsWithinRadius(fix.latitude, fix.longitude, radius, into: &cells)
        }

        let source: CellSource = flew ? .air : .ground
        let fresh = index.addAll(cells)
        if flew {
            airIndex.addAll(fresh)
        } else {
            promoteToGround(cells)
        }
        persist(fix: fix, freshKeys: fresh, distanceMeters: distance, settings: settings, source: source)
        anchor = fix
        publish(fix)
        return .recorded(newCells: fresh.count, distanceMeters: distance)
    }

    /// A fix that did not move far enough to count as travel still refreshes the fog around you.
    private func recordStationary(_ fix: Fix, settings: RoamedSettings) -> RecordOutcome {
        let cells = fog.cellsWithinRadius(
            fix.latitude, fix.longitude, Double(settings.revealRadiusMeters)
        )
        let fresh = index.addAll(cells)
        promoteToGround(cells)
        persist(fix: fix, freshKeys: fresh, distanceMeters: 0.0, settings: settings, source: .ground)
        publish(fix)
        return .recorded(newCells: fresh.count, distanceMeters: 0.0)
    }

    /**
     Reclassifies squares that were only ever flown over and have now actually been visited.

     Every landing does this: the flight ribbon covers the airport it ends at, and the first fix on
     the ground there is standing in squares currently marked as flown.
     */
    private func promoteToGround<S: Sequence>(_ cells: S) where S.Element == CellKeyValue {
        if airIndex.size == 0 { return }
        let promoted = airIndex.removeAll(cells)
        guard !promoted.isEmpty else { return }
        do {
            try database.setSource(CellSource.ground.id, for: promoted)
        } catch {
            RoamedLog.warn("could not reclassify flown ground", error)
        }
    }

    private func persist(
        fix: Fix,
        freshKeys: [CellKeyValue],
        distanceMeters: Double,
        settings: RoamedSettings,
        source: CellSource
    ) {
        let now = fix.timestamp
        do {
            if !freshKeys.isEmpty {
                for chunk in freshKeys.chunked(into: ExplorationRepository.importChunk) {
                    try database.insertNewCells(
                        chunk.map { key in
                            ExploredCellRow(
                                x: CellKey.x(key), y: CellKey.y(key), firstSeen: now,
                                lastSeen: now, visits: 1, source: source.id
                            )
                        }
                    )
                }
            }
            // Bump the visit counter for the cell you are actually standing in - but not if it was
            // only just created, which already counts as visit one.
            let hereX = TileMath.cellX(fix.longitude, RevealZoom.z)
            let hereY = TileMath.cellY(fix.latitude, RevealZoom.z)
            if !freshKeys.contains(CellKey.pack(hereX, hereY)) {
                try database.markVisited(x: hereX, y: hereY, now: now)
            }

            if settings.keepRawFixesDays > 0 {
                try database.insertTrackPoint(
                    TrackPointRow(
                        timestamp: now, latitude: fix.latitude, longitude: fix.longitude,
                        altitude: fix.altitude, accuracy: fix.accuracy, speed: fix.speed
                    )
                )
            }
            try database.addToDay(
                LocalDate.of(epochMillis: now), distanceMeters: distanceMeters, newCells: freshKeys.count
            )
        } catch {
            RoamedLog.warn("could not write a fix", error)
        }
    }

    /**
     Uncovers the ground covered by tracks imported from elsewhere - a Google Timeline export, a
     GPX from another app - so a trip the tracker missed can still be put on the map.
     */
    func importTracks(_ tracks: [ImportedTrack], settings: RoamedSettings) throws -> TrackImportResult {
        let radius = Double(settings.revealRadiusMeters)
        var pointCount = 0
        // Earliest timestamp wins, so an imported cell is dated when it was actually first crossed.
        var discovered: [CellKeyValue: Int64] = [:]
        // A cell reached both ways is ground: having flown over somewhere you also walked adds
        // nothing to what you know of it, and must not take the credit away.
        var walked = Set<CellKeyValue>()
        var flown = Set<CellKeyValue>()

        for track in tracks {
            var previous: ImportedFix?
            for point in track.points {
                pointCount += 1
                var cells = Set<CellKeyValue>()
                let flightLeg = previous.map { settings.uncoverFlightPaths && flownBetween($0, point) } ?? false
                if let from = previous, flightLeg {
                    fog.cellsAlongFlight(
                        from.latitude, from.longitude, point.latitude, point.longitude,
                        radiusMeters: radius, into: &cells
                    )
                } else if let from = previous, joinable(from, point, contiguous: track.contiguous) {
                    fog.cellsAlongSegment(
                        from.latitude, from.longitude, point.latitude, point.longitude,
                        radiusMeters: radius, into: &cells
                    )
                } else {
                    fog.cellsWithinRadius(point.latitude, point.longitude, radius, into: &cells)
                }
                let stamp = point.timestamp ?? 0
                for cell in cells {
                    if let existing = discovered[cell] {
                        if stamp >= 1 && stamp < existing { discovered[cell] = stamp }
                    } else {
                        discovered[cell] = stamp
                    }
                }
                if flightLeg { flown.formUnion(cells) } else { walked.formUnion(cells) }
                previous = point
            }
        }

        let fresh = discovered.filter { !index.contains($0.key) }
        for chunk in Array(fresh).chunked(into: ExplorationRepository.importChunk) {
            try database.insertNewCells(
                chunk.map { (key, stamp) in
                    let source: CellSource =
                        (flown.contains(key) && !walked.contains(key)) ? .air : .ground
                    return ExploredCellRow(
                        x: CellKey.x(key), y: CellKey.y(key), firstSeen: stamp,
                        lastSeen: stamp, visits: 1, source: source.id
                    )
                }
            )
        }
        index.addAll(fresh.keys)
        airIndex.addAll(fresh.keys.filter { flown.contains($0) && !walked.contains($0) })
        // Ground in this import beats a flight recorded over the same square earlier.
        promoteToGround(walked)
        publish(state.value.lastFix)
        return TrackImportResult(trackCount: tracks.count, pointCount: pointCount, newCells: fresh.count)
    }

    /**
     Whether an imported leg was flown.

     Timestamps are required rather than guessed at: the only evidence separating a flight from a
     tracker that slept through a drive is the speed, and without two times there is no speed.
     */
    private func flownBetween(_ from: ImportedFix, _ to: ImportedFix) -> Bool {
        guard let start = from.timestamp, let end = to.timestamp else { return false }
        let moved = Geo.distanceMeters(from.latitude, from.longitude, to.latitude, to.longitude)
        return isFlight(moved, Double(end - start) / 1000.0)
    }

    /**
     Whether the road between two imported points may be filled in.

     For recorded history this is the same rule live tracking uses: near enough, and soon enough,
     to be one continuous leg. A file that declares its points to be a single path is taken at its
     word instead, subject only to a sanity limit, because a turn-by-turn route can put fifty
     kilometres of motorway between two waypoints and still be one unbroken drive.
     */
    private func joinable(_ from: ImportedFix, _ to: ImportedFix, contiguous: Bool) -> Bool {
        let moved = Geo.distanceMeters(from.latitude, from.longitude, to.latitude, to.longitude)
        if contiguous { return moved <= ExplorationRepository.contiguousSanityLimitMeters }
        if moved > FogEngine.defaultMaxGapMeters { return false }
        // Without timestamps the file's own ordering is the only evidence there is.
        guard let start = from.timestamp, let end = to.timestamp else { return true }
        return isOneLeg(moved, Double(end - start) / 1000.0)
    }

    // MARK: - Replaying a day

    /// The most recent days with anything recorded in them, newest first.
    func recordedDays(limit: Int) -> [RecordedDay] {
        (try? database.recordedDays(limit: limit)) ?? []
    }

    /// One day's fixes, cut into the legs and gaps a replay walks.
    func dayPath(from start: Int64, to end: Int64) -> DayPath {
        let rows = (try? database.trackPoints(from: start, to: end)) ?? []
        return DayPath(
            points: rows.map {
                TrackPointRecord(
                    timestamp: $0.timestamp, latitude: $0.latitude, longitude: $0.longitude,
                    altitude: $0.altitude, accuracy: $0.accuracy, speed: $0.speed
                )
            }
        )
    }

    /**
     Uncovers the ground across a gap, because you say you crossed it.

     The route is not invented here. A straight fill walks the great circle, which is what a
     flight does; a road fill walks the line the maps service handed back. Either way the cells
     are written exactly as a recorded journey's would be, dated to when the gap began, so the
     figures and the map stay one thing.

     The two are recorded differently on purpose. A straight line between two fixes is uncovered
     ground that nobody travelled along, which is what the flown source already means and why it
     is tinted; a road route is a claim that you drove it, so it counts as travelled.
     */
    @discardableResult
    func fillGap(
        from: TrackPointRecord,
        to: TrackPointRecord,
        with fill: GapFill,
        settings: RoamedSettings
    ) throws -> Int {
        let radius = Double(settings.revealRadiusMeters)
        var cells = Set<CellKeyValue>()
        let source: CellSource

        switch fill {
        case .straightLine:
            fog.cellsAlongFlight(
                from.latitude, from.longitude, to.latitude, to.longitude,
                radiusMeters: radius, into: &cells
            )
            source = .air
        case .roads(let route):
            guard route.count >= 2 else { return 0 }
            for index in 1..<route.count {
                fog.cellsAlongSegment(
                    route[index - 1].latitude, route[index - 1].longitude,
                    route[index].latitude, route[index].longitude,
                    radiusMeters: radius,
                    // The route is already a path, so the rule that refuses to bridge a long hop
                    // between two unrelated fixes has nothing to protect here.
                    maxGapMeters: ExplorationRepository.routeStepLimitMeters,
                    into: &cells
                )
            }
            source = .ground
        }

        let fresh = index.addAll(cells)
        if source == .air {
            airIndex.addAll(fresh)
        } else {
            promoteToGround(cells)
        }
        let stamp = from.timestamp
        for chunk in fresh.chunked(into: ExplorationRepository.importChunk) {
            try database.insertNewCells(
                chunk.map {
                    ExploredCellRow(
                        x: CellKey.x($0), y: CellKey.y($0), firstSeen: stamp,
                        lastSeen: to.timestamp, visits: 1, source: source.id
                    )
                }
            )
        }
        publish(state.value.lastFix)
        return fresh.count
    }

    // MARK: - Places you stop

    /**
     Turns fixes into visits, picking up where the last scan left off.

     Incremental on purpose. The visits outlive the fixes they were found in - raw fixes are
     pruned on a schedule, and a year of "how often have I been there" should not go with them -
     so each run reads only what is new and writes what it finds down for good.
     */
    @discardableResult
    func scanForVisits() -> Int {
        let stored = (try? database.metaValue(ExplorationRepository.visitWatermarkKey)) ?? nil
        var from = stored.flatMap { Int64($0) } ?? 0
        let detector = VisitDetector()
        var added = 0

        // In batches, because the first run after an update starts at zero and a year of fixes
        // is far too much to hold at once.
        for _ in 0..<ExplorationRepository.visitScanBatches {
            guard let rows = try? database.trackPoints(
                from: from, limit: ExplorationRepository.visitScanBatchSize
            ), !rows.isEmpty else { break }

            let scan = detector.scan(
                rows.map {
                    TrackPointRecord(
                        timestamp: $0.timestamp, latitude: $0.latitude, longitude: $0.longitude
                    )
                }
            )
            for stay in scan.stays where record(stay) { added += 1 }

            // A batch that ends inside an unfinished stay hands back where that stay began, so
            // the next batch re-reads it. If that is the start of this batch, the stay fills the
            // whole of it and there is nothing more to learn until more fixes exist - stop rather
            // than read the same twenty thousand fixes round and round.
            guard scan.resumeFrom > from else { break }
            from = scan.resumeFrom
            try? database.setMetaValue(ExplorationRepository.visitWatermarkKey, String(from))
            if rows.count < ExplorationRepository.visitScanBatchSize { break }
        }
        return added
    }

    /**
     Files one stay against a place, making the place if it is somewhere new.

     Matching is by distance to a place's anchor, within a radius a little wider than the one that
     found the stay: a warehouse car park is bigger than the stay that found it, and parking at
     the other end of it should not invent a second warehouse next door.
     */
    private func record(_ stay: Stay) -> Bool {
        do {
            let placeId = try matchingPlace(stay) ?? database.insertPlace(
                latitude: stay.latitude,
                longitude: stay.longitude,
                name: ExplorationRepository.provisionalName(stay),
                at: stay.arrival
            )
            return try database.recordVisit(
                placeId: placeId, arrival: stay.arrival, departure: stay.departure,
                latitude: stay.latitude, longitude: stay.longitude
            )
        } catch {
            RoamedLog.warn("could not record a visit", error)
            return false
        }
    }

    private func matchingPlace(_ stay: Stay) throws -> Int64? {
        let radius = ExplorationRepository.placeMergeRadiusMeters
        let latitudeSpan = radius / 111_320.0
        // Longitude degrees shrink towards the poles, so the box has to widen to match.
        let cosine = max(cos(TileMath.degToRad(stay.latitude)), 0.01)
        let longitudeSpan = latitudeSpan / cosine

        let nearby = try database.places(
            between: stay.latitude - latitudeSpan, stay.latitude + latitudeSpan,
            and: stay.longitude - longitudeSpan, stay.longitude + longitudeSpan
        )
        return nearby
            .map { ($0.id, Geo.distanceMeters($0.latitude, $0.longitude, stay.latitude, stay.longitude)) }
            .filter { $0.1 <= radius }
            .min { $0.1 < $1.1 }?
            .0
    }

    /// Until a lookup has run, a place is called where it is.
    private static func provisionalName(_ stay: Stay) -> String {
        String(format: "%.4f, %.4f", stay.latitude, stay.longitude)
    }

    func places(limit: Int = 500) -> [PlaceRow] {
        (try? database.places(limit: limit)) ?? []
    }

    func place(id: Int64) -> PlaceRow? {
        (try? database.place(id: id)) ?? nil
    }

    func visits(placeId: Int64, limit: Int = 200) -> [VisitRow] {
        (try? database.visits(placeId: placeId, limit: limit)) ?? []
    }

    /**
     The towns you have been to, most-visited first.

     Rolled up from the stops and never from the fog. The map knows every town the road went
     through, and going through a town is not going to it - counting uncovered ground would credit
     you with every village on the way to the airport.
     */
    func towns() -> [Town] {
        TownRollup.of((try? database.townStays()) ?? [])
    }

    /// The places inside one town, most-visited first.
    func places(in town: TownKey) -> [PlaceRow] {
        (try? database.places(in: town)) ?? []
    }

    func placesNeedingNames(limit: Int) -> [PlaceRow] {
        (try? database.placesNeedingNames(limit: limit)) ?? []
    }

    /// Records what a lookup found, unless somebody has already named the place by hand.
    func nameFound(
        placeId: Int64, name: String?, locality: String?, adminArea: String?, countryCode: String?
    ) {
        do {
            if let name, !name.isEmpty {
                try database.setPlaceDetails(
                    id: placeId, name: name, locality: locality,
                    adminArea: adminArea, countryCode: countryCode
                )
            } else {
                // Nothing better to call it, but asking again every time would be rude to a
                // service that rate-limits and pointless besides.
                try database.markPlaceLookedUp(id: placeId)
            }
        } catch {
            RoamedLog.warn("could not store a place name", error)
        }
    }

    func rename(placeId: Int64, to name: String) {
        do {
            try database.renamePlace(id: placeId, to: name)
        } catch {
            RoamedLog.warn("could not rename a place", error)
        }
    }

    func placeTotals() -> (places: Int, visits: Int) {
        ((try? database.placeCount()) ?? 0, (try? database.visitCount()) ?? 0)
    }

    /// Drops raw fixes older than the retention window. The fog itself is never pruned.
    @discardableResult
    func pruneRawFixes(keepDays: Int) -> Int {
        guard keepDays > 0 else { return 0 }
        let cutoff = clock() - Int64(keepDays) * ExplorationRepository.millisPerDay
        return (try? database.deleteTrackPointsOlderThan(cutoff)) ?? 0
    }

    /**
     The most recent fixes within the window, oldest first.

     The limit takes the *newest* rows and they are turned back round here. Taking the oldest
     instead would mean that on a busy day the trail stopped partway through it and never showed
     where you had just been, which is the half anyone looking at a trail actually wants.
     */
    func recentTrail(since: Int64, limit: Int = 2_000) -> [TrackPointRow] {
        Array(((try? database.newestTrackPoints(since: since, limit: limit)) ?? []).reversed())
    }

    func recordPlace(_ place: VisitedPlaceRow) {
        do {
            try database.recordPlace(place)
        } catch {
            RoamedLog.warn("could not record a place", error)
        }
    }

    func summary() -> ExplorationSummary {
        let area = index.areaSquareMeters
        var summary = ExplorationSummary()
        summary.cellCount = index.size
        summary.areaSquareMeters = area
        summary.flownSquareMeters = airIndex.areaSquareMeters
        summary.percentOfSurface = ExplorationStats.percentOfEarthSurface(area)
        summary.percentOfLand = ExplorationStats.percentOfEarthLand(area)
        summary.totalDistanceMeters = (try? database.totalDistance()) ?? 0
        summary.distanceThisYearMeters = (try? database.distanceSince(LocalDate.startOfYear())) ?? 0
        summary.activeDays = (try? database.activeDays()) ?? 0
        summary.firstDate = try? database.firstDate()
        summary.countryCount = (try? database.countryCount()) ?? 0
        summary.places = (try? database.allPlaces()) ?? []
        summary.newCellsPerYear = (try? database.newCellsPerYear()) ?? []
        summary.recentDays = (try? database.recentDays(limit: ExplorationRepository.recentDays)) ?? []
        summary.discoveryByDay =
            (try? database.newCellsByDay(from: ExplorationRepository.discoveryWindowStart())) ?? []
        summary.rawFixCount = (try? database.trackPointCount()) ?? 0
        return summary
    }

    /// New ground per day, keyed by local date, over the window the day lists cover.
    func newGroundByDay() -> [String: DayDiscovery] {
        let rows =
            (try? database.newCellsByDay(from: ExplorationRepository.discoveryWindowStart())) ?? []
        // One row per date by construction, the grouping having already been done in SQL.
        return Dictionary(rows.map { ($0.date, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /**
     The fog as a timeline that can be wound back and forth.

     Built on demand and handed over outright rather than kept: it is a second copy of every square
     you have uncovered, and nothing should be paying for that while the time machine is shut.
     */
    func fogHistory() -> FogHistory {
        FogHistory(cells: (try? database.timedCells()) ?? [])
    }

    func clearEverything() throws {
        try database.deleteEverything()
        index.clear()
        airIndex.clear()
        anchor = nil
        publish(nil)
    }

    func writeBackup(to out: TextSink, appVersion: String) throws {
        let cellCount = try database.cellCount()
        let sink = BackupSink(out)
        try sink.begin(exportedAt: clock(), appVersion: appVersion, cellCount: cellCount)
        try forEachCellPage { try sink.add($0) }
        try sink.end()
    }

    func writeGeoJson(to out: TextSink) throws {
        let sink = GeoJsonSink(out)
        sink.begin()
        try forEachCellPage { sink.add($0) }
        sink.end()
    }

    func writeGpx(to out: TextSink) throws {
        let sink = GpxSink(out)
        sink.begin(trackName: "Roamed track")
        var offset = 0
        while true {
            let page = try database.trackPointPage(limit: ExplorationRepository.pageSize, offset: offset)
            for point in page {
                sink.add(
                    TrackPointRecord(
                        timestamp: point.timestamp, latitude: point.latitude,
                        longitude: point.longitude, altitude: point.altitude,
                        accuracy: point.accuracy, speed: point.speed
                    )
                )
            }
            if page.count < ExplorationRepository.pageSize { break }
            offset += ExplorationRepository.pageSize
        }
        sink.end()
    }

    /**
     Merges a backup into whatever is already recorded.

     Merging rather than replacing is deliberate: importing a backup from an old phone should add
     to the map, not wipe the last month off it.
     */
    func importBackup(_ text: String) throws -> Int {
        let records = try BackupReader.read(text)
        var added = 0
        for chunk in records.chunked(into: ExplorationRepository.importChunk) {
            let fresh = chunk.filter { !index.contains(CellKey.pack($0.x, $0.y)) }
            guard !fresh.isEmpty else { continue }
            try database.insertNewCells(
                fresh.map {
                    ExploredCellRow(
                        x: $0.x, y: $0.y, firstSeen: $0.firstSeen, lastSeen: $0.lastSeen,
                        visits: $0.visits, source: $0.source.id
                    )
                }
            )
            index.addAll(fresh.map { CellKey.pack($0.x, $0.y) })
            airIndex.addAll(fresh.filter { $0.source == .air }.map { CellKey.pack($0.x, $0.y) })
            added += fresh.count
        }
        publish(state.value.lastFix)
        return added
    }

    /// Walks every stored cell a page at a time, so an export never holds the lot in memory.
    private func forEachCellPage(_ action: (CellRecord) throws -> Void) throws {
        var offset = 0
        while true {
            let page = try database.cellPage(limit: ExplorationRepository.pageSize, offset: offset)
            for cell in page {
                try action(
                    CellRecord(
                        x: cell.x, y: cell.y, firstSeen: cell.firstSeen, lastSeen: cell.lastSeen,
                        visits: cell.visits, source: CellSource.of(cell.source)
                    )
                )
            }
            if page.count < ExplorationRepository.pageSize { break }
            offset += ExplorationRepository.pageSize
        }
    }

    private func publish(_ fix: Fix? = nil) {
        state.value = FogState(
            loaded: true,
            version: index.version,
            cellCount: index.size,
            areaSquareMeters: index.areaSquareMeters,
            lastFix: fix ?? state.value.lastFix
        )
    }

    /**
     How far a fix has to move before it counts as movement rather than noise.

     A stationary phone with a 30 m fix will wander tens of metres between readings; without this
     the odometer would climb all night.
     */
    private func jitterThreshold(_ accuracy: Double?) -> Double {
        max(ExplorationRepository.minJitterMeters, (accuracy ?? 0) * 0.6)
    }

    private static let pageSize = 5_000
    private static let importChunk = 2_000
    private static let recentDays = 30

    /// How many days of new-ground figures the stats screen keeps on hand.
    private static let discoveryDays = 30
    private static let minJitterMeters = 10.0

    /// Only a guard against a corrupt file; a declared path is otherwise trusted.
    private static let contiguousSanityLimitMeters = 500_000.0

    /// Longest hop allowed between two points of a route somebody else worked out for us.
    private static let routeStepLimitMeters = 200_000.0

    /**
     Midnight at the start of the oldest day the new-ground figures cover.

     A floor on the query rather than a limit on its rows: the whole point of asking is that the
     answer is grouped by local day, which no index can help with, so the index on `firstSeen` has
     to do the narrowing instead. A million squares uncovered over a decade, read in full to show
     the last month, would make opening the Stats tab a visible wait.
     */
    private static func discoveryWindowStart(_ now: Date = Date()) -> Int64 {
        let start = Calendar.current.startOfDay(for: now)
        let oldest = Calendar.current.date(
            byAdding: .day, value: -(ExplorationRepository.discoveryDays - 1), to: start
        ) ?? start
        return Int64(oldest.timeIntervalSince1970 * 1000)
    }

    /// Where the visit scan got to last time, as epoch milliseconds in the `meta` table.
    private static let visitWatermarkKey = "visit_scan_from"

    /// Fixes read at once. Enough to hold several days, small enough to hold at all.
    private static let visitScanBatchSize = 20_000

    /// A ceiling on one call's work; whatever is left waits for the next.
    private static let visitScanBatches = 60

    /**
     How close a stay has to be to a known place to count as the same place.

     Wider than the radius that found the stay, because a stay is a dot and a place is a site: a
     warehouse lot, a campus, a block of flats with a car park. Too tight and one address becomes
     four; too wide and the corner shop is swallowed by the supermarket.
     */
    private static let placeMergeRadiusMeters = 170.0
    private static let millisPerDay: Int64 = 24 * 60 * 60 * 1_000
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, !isEmpty else { return isEmpty ? [] : [self] }
        return stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
