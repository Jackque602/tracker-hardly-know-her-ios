import Foundation
import RoamedCore

/// One uncovered square of the world, as it sits in the database.
struct ExploredCellRow: Sendable {
    let x: Int
    let y: Int
    let firstSeen: Int64
    let lastSeen: Int64
    let visits: Int
    let source: Int
}

/// A raw GPS fix. Kept for the trail overlay and GPX export; prunable without losing the fog.
struct TrackPointRow: Sendable {
    let timestamp: Int64
    let latitude: Double
    let longitude: Double
    let altitude: Double?
    let accuracy: Double?
    let speed: Double?
}

/**
 Per-day totals.

 These are the durable record: raw fixes get pruned, but distance travelled and places discovered
 are rolled up here first, so the lifetime numbers never quietly shrink.
 */
struct DailyStatRow: Identifiable, Sendable {
    /// Local date, ISO-8601 (`2026-09-01`).
    let date: String
    let distanceMeters: Double
    let newCells: Int

    var id: String { date }
}

/// A country or region that has been entered at least once.
struct VisitedPlaceRow: Identifiable, Sendable {
    let countryCode: String
    let countryName: String
    let adminArea: String
    let firstSeen: Int64
    let lastSeen: Int64

    var id: String { countryCode + "/" + adminArea }
}

/// A day that has fixes in it, and so has something to replay.
struct RecordedDay: Identifiable, Sendable {
    /// Local date, ISO-8601 (`2026-09-01`) - the same keying `daily_stat` uses.
    let date: String
    let fixCount: Int
    let firstFix: Int64
    let lastFix: Int64

    var id: String { date }
}

/// Somewhere you have stopped, with the running count of how often.
struct PlaceRow: Identifiable, Sendable {
    let id: Int64
    let latitude: Double
    let longitude: Double
    let name: String
    let locality: String?
    let adminArea: String?
    let countryCode: String?
    /// 0 not looked up, 1 looked up, 2 named by hand and never to be overwritten.
    let named: Int
    let firstSeen: Int64
    let lastSeen: Int64
    let visits: Int
    let totalSeconds: Double

    var isUserNamed: Bool { named >= PlaceRow.namedByHand }
    var needsLookup: Bool { named == 0 }

    static let notLookedUp = 0
    static let lookedUp = 1
    static let namedByHand = 2

    /// "Middletown, DE" - whatever of it is known, narrowest first.
    var whereabouts: String? {
        let parts = [locality, adminArea].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// One arrival and the departure that ended it.
struct VisitRow: Identifiable, Sendable {
    let id: Int64
    let placeId: Int64
    let arrival: Int64
    let departure: Int64

    var seconds: Double { max(0, Double(departure - arrival) / 1000.0) }
}

struct YearCount: Identifiable, Sendable {
    let year: String
    let count: Int

    var id: String { year }
}

/**
 How much new ground one day turned up.

 Counted from when each square was *first* seen, not from the running total a day was credited with
 as it happened. The two disagree, and firstSeen is the one that is right: a Timeline export or a
 GPX dates its squares to the day they were actually crossed, years ago, while the day-by-day
 counter only ever knew about fixes arriving live. Reading it back from the squares themselves is
 also what lets a figure exist for every day on record rather than only the days since the feature
 was written.
 */
struct DayDiscovery: Identifiable, Sendable {
    /// Local date, ISO-8601 (`2026-09-01`).
    let date: String
    let newCells: Int
    let areaSquareMeters: Double

    var id: String { date }
}

/**
 The store, and every query the app asks of it.

 The schema is the Android build's, column for column, so a backup written by either app restores
 into the other. `user_version` carries the same numbering, which is why it starts at 2: version 1
 is the schema before flights were told apart from ground travel, and the migration to add that
 column is written out rather than dropping the table - the fog is the whole of what this app is.
 */
final class RoamedDatabase: @unchecked Sendable {

    static let name = "roamed.sqlite"
    private static let schemaVersion = 3

    private let db: SQLiteDatabase

    init(url: URL) throws {
        db = try SQLiteDatabase(url: url)
        try migrate()
    }

    /// A store that lives only as long as the app does. The fallback when the real one will not open.
    init(inMemory: Bool) throws {
        db = try SQLiteDatabase(path: ":memory:")
        try migrate()
    }

    static func defaultURL() throws -> URL {
        let directory = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        return directory.appendingPathComponent(name)
    }

    /**
     Places you stop, and the times you stopped there.

     Separate from `visited_place`, which answers a different question: that one is a flat list of
     countries and regions the geocoder has put you in, with no notion of arriving or leaving.
     These two know about visits.

     `named` is how far the naming has got: 0 nothing yet, 1 looked up, 2 named by hand. The last
     of those is never overwritten, because a lookup that disagrees with the person who was
     standing there is the one that is wrong.
     */
    private static let placeTables = """
        CREATE TABLE IF NOT EXISTS place (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            latitude REAL NOT NULL,
            longitude REAL NOT NULL,
            name TEXT NOT NULL,
            locality TEXT,
            adminArea TEXT,
            countryCode TEXT,
            named INTEGER NOT NULL DEFAULT 0,
            firstSeen INTEGER NOT NULL,
            lastSeen INTEGER NOT NULL,
            visits INTEGER NOT NULL DEFAULT 0,
            totalSeconds REAL NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS index_place_visits ON place (visits);
        CREATE INDEX IF NOT EXISTS index_place_named ON place (named);

        CREATE TABLE IF NOT EXISTS visit (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            placeId INTEGER NOT NULL,
            arrival INTEGER NOT NULL,
            departure INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS index_visit_place ON visit (placeId);
        CREATE INDEX IF NOT EXISTS index_visit_arrival ON visit (arrival);
        -- One arrival at one place is one visit, however many times a scan reconsiders it. The
        -- watermark should already prevent a second look, but a lost watermark must not double
        -- everybody's counts.
        CREATE UNIQUE INDEX IF NOT EXISTS index_visit_once ON visit (placeId, arrival);

        CREATE TABLE IF NOT EXISTS meta (
            key TEXT NOT NULL PRIMARY KEY,
            value TEXT NOT NULL
        );
        """

    private func migrate() throws {
        let existing = db.userVersion
        if existing == 0 {
            try db.execute(
                """
                CREATE TABLE IF NOT EXISTS explored_cell (
                    x INTEGER NOT NULL,
                    y INTEGER NOT NULL,
                    firstSeen INTEGER NOT NULL,
                    lastSeen INTEGER NOT NULL,
                    visits INTEGER NOT NULL,
                    source INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (x, y)
                );
                CREATE INDEX IF NOT EXISTS index_explored_cell_firstSeen ON explored_cell (firstSeen);
                CREATE INDEX IF NOT EXISTS index_explored_cell_source ON explored_cell (source);

                CREATE TABLE IF NOT EXISTS track_point (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    timestamp INTEGER NOT NULL,
                    latitude REAL NOT NULL,
                    longitude REAL NOT NULL,
                    altitude REAL,
                    accuracy REAL,
                    speed REAL
                );
                CREATE INDEX IF NOT EXISTS index_track_point_timestamp ON track_point (timestamp);

                CREATE TABLE IF NOT EXISTS daily_stat (
                    date TEXT NOT NULL PRIMARY KEY,
                    distanceMeters REAL NOT NULL,
                    newCells INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS visited_place (
                    countryCode TEXT NOT NULL,
                    countryName TEXT NOT NULL,
                    adminArea TEXT NOT NULL,
                    firstSeen INTEGER NOT NULL,
                    lastSeen INTEGER NOT NULL,
                    PRIMARY KEY (countryCode, adminArea)
                );
                """
            )
            try db.execute(RoamedDatabase.placeTables)
            try db.setUserVersion(RoamedDatabase.schemaVersion)
            return
        }
        if existing < 2 {
            // Adds the column that says whether a cell was travelled or flown over. Written out
            // rather than recreating the table, because that would delete every square uncovered.
            try db.execute("ALTER TABLE explored_cell ADD COLUMN source INTEGER NOT NULL DEFAULT 0")
            try db.execute(
                "CREATE INDEX IF NOT EXISTS index_explored_cell_source ON explored_cell (source)"
            )
            try db.setUserVersion(2)
        }
        if existing < 3 {
            // Purely additive: the visit tables start empty and fill themselves from the fixes
            // already on disk the first time the Places tab is opened.
            try db.execute(RoamedDatabase.placeTables)
            try db.setUserVersion(3)
        }
    }

    // MARK: - Explored cells

    func loadAllCells() throws -> [ExploredCellRow] {
        var rows: [ExploredCellRow] = []
        try db.query("SELECT x, y, firstSeen, lastSeen, visits, source FROM explored_cell") { row in
            rows.append(
                ExploredCellRow(
                    x: row.int(0), y: row.int(1), firstSeen: row.int64(2),
                    lastSeen: row.int64(3), visits: row.int(4), source: row.int(5)
                )
            )
        }
        return rows
    }

    func cellCount() throws -> Int {
        try db.scalar("SELECT COUNT(*) FROM explored_cell")?.intValue ?? 0
    }

    /// New cells only; an existing cell keeps its original firstSeen.
    func insertNewCells(_ cells: [ExploredCellRow]) throws {
        guard !cells.isEmpty else { return }
        try db.transaction {
            for cell in cells {
                try db.run(
                    """
                    INSERT OR IGNORE INTO explored_cell (x, y, firstSeen, lastSeen, visits, source)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    [
                        .int(cell.x), .int(cell.y), .integer(cell.firstSeen),
                        .integer(cell.lastSeen), .int(cell.visits), .int(cell.source),
                    ]
                )
            }
        }
    }

    func markVisited(x: Int, y: Int, now: Int64) throws {
        try db.run(
            "UPDATE explored_cell SET lastSeen = ?, visits = visits + 1 WHERE x = ? AND y = ?",
            [.integer(now), .int(x), .int(y)]
        )
    }

    /**
     Reclassifies cells.

     Used to promote squares from flown-over to travelled the first time you actually go there.
     The reverse never happens: flying over somewhere you have already walked tells you nothing new
     about it, and must not take the credit for it away.
     */
    func setSource(_ source: Int, for keys: [CellKeyValue]) throws {
        guard !keys.isEmpty else { return }
        try db.transaction {
            for key in keys {
                try db.run(
                    "UPDATE explored_cell SET source = ? WHERE x = ? AND y = ?",
                    [.int(source), .int(CellKey.x(key)), .int(CellKey.y(key))]
                )
            }
        }
    }

    func newCellsPerYear() throws -> [YearCount] {
        var rows: [YearCount] = []
        try db.query(
            """
            SELECT strftime('%Y', firstSeen / 1000, 'unixepoch', 'localtime') AS year, COUNT(*) AS count
            FROM explored_cell
            WHERE firstSeen > 0
            GROUP BY year
            ORDER BY year DESC
            """
        ) { row in
            rows.append(YearCount(year: row.text(0), count: row.int(1)))
        }
        return rows
    }

    /**
     New squares per local day, newest first, for everything uncovered since `from`.

     Grouped by row as well as by day so the area can be totted up without reading a million
     primary keys back into memory: every square in one row of the grid has exactly the same area,
     so a count per row is all the arithmetic needs. A well-travelled day touches a few dozen rows.
     */
    func newCellsByDay(from start: Int64) throws -> [DayDiscovery] {
        var counts: [String: (cells: Int, area: Double)] = [:]
        var order: [String] = []
        try db.query(
            """
            SELECT strftime('%Y-%m-%d', firstSeen / 1000, 'unixepoch', 'localtime') AS day,
                   y, COUNT(*)
            FROM explored_cell
            WHERE firstSeen >= ?
            GROUP BY day, y
            ORDER BY day DESC
            """,
            [.integer(start)]
        ) { row in
            let day = row.text(0)
            let cells = row.int(2)
            if counts[day] == nil { order.append(day) }
            let area = Double(cells) * TileMath.areaOfRow(row.int(1), RevealZoom.z)
            counts[day, default: (0, 0)].cells += cells
            counts[day, default: (0, 0)].area += area
        }
        return order.compactMap { day in
            guard let total = counts[day] else { return nil }
            return DayDiscovery(date: day, newCells: total.cells, areaSquareMeters: total.area)
        }
    }

    /**
     Every square with only what winding time back needs: where it is, when it appeared, and how.

     Its own query rather than ``loadAllCells()`` because of what it costs to hold. A well-travelled
     map is hundreds of thousands of squares and the full row carries three fields the timeline has
     no use for, which at that scale is tens of megabytes of nothing.
     */
    func timedCells() throws -> [TimedCell] {
        var rows: [TimedCell] = []
        rows.reserveCapacity((try? cellCount()) ?? 0)
        try db.query("SELECT x, y, firstSeen, source FROM explored_cell") { row in
            rows.append(
                TimedCell(
                    key: CellKey.pack(row.int(0), row.int(1)),
                    firstSeen: row.int64(2),
                    flown: row.int(3) == CellSource.air.id
                )
            )
        }
        return rows
    }

    func cellPage(limit: Int, offset: Int) throws -> [ExploredCellRow] {
        var rows: [ExploredCellRow] = []
        try db.query(
            "SELECT x, y, firstSeen, lastSeen, visits, source FROM explored_cell ORDER BY y, x LIMIT ? OFFSET ?",
            [.int(limit), .int(offset)]
        ) { row in
            rows.append(
                ExploredCellRow(
                    x: row.int(0), y: row.int(1), firstSeen: row.int64(2),
                    lastSeen: row.int64(3), visits: row.int(4), source: row.int(5)
                )
            )
        }
        return rows
    }

    // MARK: - Track points

    func insertTrackPoint(_ point: TrackPointRow) throws {
        try db.run(
            """
            INSERT INTO track_point (timestamp, latitude, longitude, altitude, accuracy, speed)
            VALUES (?, ?, ?, ?, ?, ?)
            """,
            [
                .integer(point.timestamp), .real(point.latitude), .real(point.longitude),
                .optionalReal(point.altitude), .optionalReal(point.accuracy), .optionalReal(point.speed),
            ]
        )
    }

    /// Newest first, so a limit keeps the most recent fixes rather than the oldest ones.
    func newestTrackPoints(since: Int64, limit: Int) throws -> [TrackPointRow] {
        var rows: [TrackPointRow] = []
        try db.query(
            """
            SELECT timestamp, latitude, longitude, altitude, accuracy, speed FROM track_point
            WHERE timestamp >= ? ORDER BY timestamp DESC LIMIT ?
            """,
            [.integer(since), .int(limit)]
        ) { row in
            rows.append(
                TrackPointRow(
                    timestamp: row.int64(0), latitude: row.double(1), longitude: row.double(2),
                    altitude: row.optionalDouble(3), accuracy: row.optionalDouble(4),
                    speed: row.optionalDouble(5)
                )
            )
        }
        return rows
    }

    func trackPointPage(limit: Int, offset: Int) throws -> [TrackPointRow] {
        var rows: [TrackPointRow] = []
        try db.query(
            """
            SELECT timestamp, latitude, longitude, altitude, accuracy, speed FROM track_point
            ORDER BY timestamp ASC LIMIT ? OFFSET ?
            """,
            [.int(limit), .int(offset)]
        ) { row in
            rows.append(
                TrackPointRow(
                    timestamp: row.int64(0), latitude: row.double(1), longitude: row.double(2),
                    altitude: row.optionalDouble(3), accuracy: row.optionalDouble(4),
                    speed: row.optionalDouble(5)
                )
            )
        }
        return rows
    }

    /// Every fix in a window, oldest first, which is the order a replay walks them in.
    func trackPoints(from start: Int64, to end: Int64) throws -> [TrackPointRow] {
        var rows: [TrackPointRow] = []
        try db.query(
            """
            SELECT timestamp, latitude, longitude, altitude, accuracy, speed FROM track_point
            WHERE timestamp >= ? AND timestamp < ? ORDER BY timestamp ASC
            """,
            [.integer(start), .integer(end)]
        ) { row in
            rows.append(
                TrackPointRow(
                    timestamp: row.int64(0), latitude: row.double(1), longitude: row.double(2),
                    altitude: row.optionalDouble(3), accuracy: row.optionalDouble(4),
                    speed: row.optionalDouble(5)
                )
            )
        }
        return rows
    }

    /// The next `limit` fixes at or after a timestamp, oldest first.
    func trackPoints(from start: Int64, limit: Int) throws -> [TrackPointRow] {
        var rows: [TrackPointRow] = []
        try db.query(
            """
            SELECT timestamp, latitude, longitude, altitude, accuracy, speed FROM track_point
            WHERE timestamp >= ? ORDER BY timestamp ASC LIMIT ?
            """,
            [.integer(start), .int(limit)]
        ) { row in
            rows.append(
                TrackPointRow(
                    timestamp: row.int64(0), latitude: row.double(1), longitude: row.double(2),
                    altitude: row.optionalDouble(3), accuracy: row.optionalDouble(4),
                    speed: row.optionalDouble(5)
                )
            )
        }
        return rows
    }

    /**
     The most recent days that have any fixes at all, newest first.

     Grouped by local date rather than by a rolling window of hours, because a day means the one
     you lived: an evening walk in California belongs to that evening and not to the next morning
     in London. Days you did not go out simply are not here - there would be nothing to play.
     */
    func recordedDays(limit: Int) throws -> [RecordedDay] {
        var rows: [RecordedDay] = []
        try db.query(
            """
            SELECT strftime('%Y-%m-%d', timestamp / 1000, 'unixepoch', 'localtime') AS day,
                   COUNT(*), MIN(timestamp), MAX(timestamp)
            FROM track_point
            GROUP BY day
            ORDER BY day DESC
            LIMIT ?
            """,
            [.int(limit)]
        ) { row in
            rows.append(
                RecordedDay(
                    date: row.text(0), fixCount: row.int(1),
                    firstFix: row.int64(2), lastFix: row.int64(3)
                )
            )
        }
        return rows
    }

    func trackPointCount() throws -> Int {
        try db.scalar("SELECT COUNT(*) FROM track_point")?.intValue ?? 0
    }

    @discardableResult
    func deleteTrackPointsOlderThan(_ cutoff: Int64) throws -> Int {
        try db.run("DELETE FROM track_point WHERE timestamp < ?", [.integer(cutoff)])
    }

    // MARK: - Daily stats

    /// Update-then-insert inside one transaction, so no other writer can slip a row in between.
    func addToDay(_ date: String, distanceMeters: Double, newCells: Int) throws {
        try db.transaction {
            let updated = try db.run(
                """
                UPDATE daily_stat
                SET distanceMeters = distanceMeters + ?, newCells = newCells + ?
                WHERE date = ?
                """,
                [.real(distanceMeters), .int(newCells), .text(date)]
            )
            if updated == 0 {
                try db.run(
                    "INSERT OR IGNORE INTO daily_stat (date, distanceMeters, newCells) VALUES (?, ?, ?)",
                    [.text(date), .real(distanceMeters), .int(newCells)]
                )
            }
        }
    }

    func totalDistance() throws -> Double {
        try db.scalar("SELECT COALESCE(SUM(distanceMeters), 0) FROM daily_stat")?.doubleValue ?? 0
    }

    func distanceSince(_ fromDate: String) throws -> Double {
        try db.scalar(
            "SELECT COALESCE(SUM(distanceMeters), 0) FROM daily_stat WHERE date >= ?",
            [.text(fromDate)]
        )?.doubleValue ?? 0
    }

    func activeDays() throws -> Int {
        try db.scalar(
            "SELECT COUNT(*) FROM daily_stat WHERE distanceMeters > 0 OR newCells > 0"
        )?.intValue ?? 0
    }

    func recentDays(limit: Int) throws -> [DailyStatRow] {
        var rows: [DailyStatRow] = []
        try db.query(
            "SELECT date, distanceMeters, newCells FROM daily_stat ORDER BY date DESC LIMIT ?",
            [.int(limit)]
        ) { row in
            rows.append(DailyStatRow(date: row.text(0), distanceMeters: row.double(1), newCells: row.int(2)))
        }
        return rows
    }

    func firstDate() throws -> String? {
        try db.scalar("SELECT MIN(date) FROM daily_stat")?.textValue
    }

    // MARK: - Visited places

    func recordPlace(_ place: VisitedPlaceRow) throws {
        try db.transaction {
            let touched = try db.run(
                "UPDATE visited_place SET lastSeen = ? WHERE countryCode = ? AND adminArea = ?",
                [.integer(place.lastSeen), .text(place.countryCode), .text(place.adminArea)]
            )
            if touched == 0 {
                try db.run(
                    """
                    INSERT OR IGNORE INTO visited_place
                        (countryCode, countryName, adminArea, firstSeen, lastSeen)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    [
                        .text(place.countryCode), .text(place.countryName), .text(place.adminArea),
                        .integer(place.firstSeen), .integer(place.lastSeen),
                    ]
                )
            }
        }
    }

    func allPlaces() throws -> [VisitedPlaceRow] {
        var rows: [VisitedPlaceRow] = []
        try db.query(
            """
            SELECT countryCode, countryName, adminArea, firstSeen, lastSeen FROM visited_place
            ORDER BY countryName, adminArea
            """
        ) { row in
            rows.append(
                VisitedPlaceRow(
                    countryCode: row.text(0), countryName: row.text(1), adminArea: row.text(2),
                    firstSeen: row.int64(3), lastSeen: row.int64(4)
                )
            )
        }
        return rows
    }

    func countryCount() throws -> Int {
        try db.scalar("SELECT COUNT(DISTINCT countryCode) FROM visited_place")?.intValue ?? 0
    }

    // MARK: - Places and visits

    private func readPlace(_ row: SQLiteDatabase.Row) -> PlaceRow {
        PlaceRow(
            id: row.int64(0), latitude: row.double(1), longitude: row.double(2),
            name: row.text(3), locality: row.optionalText(4), adminArea: row.optionalText(5),
            countryCode: row.optionalText(6), named: row.int(7), firstSeen: row.int64(8),
            lastSeen: row.int64(9), visits: row.int(10), totalSeconds: row.double(11)
        )
    }

    private static let placeColumns =
        "id, latitude, longitude, name, locality, adminArea, countryCode, named, "
        + "firstSeen, lastSeen, visits, totalSeconds"

    /**
     Places whose anchor falls in a latitude/longitude box.

     The box is the cheap half of the question; the caller measures real distance to the handful
     that come back. Doing it the other way round would mean a great-circle calculation for every
     place ever visited, every time somebody stops moving.
     */
    func places(
        between minLatitude: Double, _ maxLatitude: Double,
        and minLongitude: Double, _ maxLongitude: Double
    ) throws -> [PlaceRow] {
        var rows: [PlaceRow] = []
        try db.query(
            """
            SELECT \(RoamedDatabase.placeColumns) FROM place
            WHERE latitude BETWEEN ? AND ? AND longitude BETWEEN ? AND ?
            """,
            [.real(minLatitude), .real(maxLatitude), .real(minLongitude), .real(maxLongitude)]
        ) { rows.append(self.readPlace($0)) }
        return rows
    }

    /// Most visited first, which is the order the list is useful in.
    func places(limit: Int) throws -> [PlaceRow] {
        var rows: [PlaceRow] = []
        try db.query(
            """
            SELECT \(RoamedDatabase.placeColumns) FROM place
            ORDER BY visits DESC, totalSeconds DESC LIMIT ?
            """,
            [.int(limit)]
        ) { rows.append(self.readPlace($0)) }
        return rows
    }

    func place(id: Int64) throws -> PlaceRow? {
        var found: PlaceRow?
        try db.query(
            "SELECT \(RoamedDatabase.placeColumns) FROM place WHERE id = ?",
            [.integer(id)]
        ) { if found == nil { found = self.readPlace($0) } }
        return found
    }

    /// Places still waiting on a name, oldest first so the backlog drains in order.
    func placesNeedingNames(limit: Int) throws -> [PlaceRow] {
        var rows: [PlaceRow] = []
        try db.query(
            """
            SELECT \(RoamedDatabase.placeColumns) FROM place
            WHERE named = ? ORDER BY visits DESC, firstSeen ASC LIMIT ?
            """,
            [.int(PlaceRow.notLookedUp), .int(limit)]
        ) { rows.append(self.readPlace($0)) }
        return rows
    }

    @discardableResult
    func insertPlace(
        latitude: Double, longitude: Double, name: String, at timestamp: Int64
    ) throws -> Int64 {
        try db.run(
            """
            INSERT INTO place (latitude, longitude, name, named, firstSeen, lastSeen, visits,
                               totalSeconds)
            VALUES (?, ?, ?, ?, ?, ?, 0, 0)
            """,
            [
                .real(latitude), .real(longitude), .text(name),
                .int(PlaceRow.notLookedUp), .integer(timestamp), .integer(timestamp),
            ]
        )
        return db.lastInsertRowId
    }

    /**
     Files one visit against a place and moves the place's running totals on.

     The anchor drifts towards the middle of everywhere you have actually stood, which matters for
     somewhere big: park at the far end of a warehouse lot and the next visit should still land on
     the same place rather than inventing a neighbour.
     */
    @discardableResult
    func recordVisit(
        placeId: Int64, arrival: Int64, departure: Int64, latitude: Double, longitude: Double
    ) throws -> Bool {
        return try db.transaction {
            let inserted = try db.run(
                "INSERT OR IGNORE INTO visit (placeId, arrival, departure) VALUES (?, ?, ?)",
                [.integer(placeId), .integer(arrival), .integer(departure)]
            )
            guard inserted > 0 else { return false }
            try db.run(
                """
                UPDATE place SET
                    visits = visits + 1,
                    totalSeconds = totalSeconds + ?,
                    lastSeen = MAX(lastSeen, ?),
                    firstSeen = MIN(firstSeen, ?),
                    latitude = (latitude * visits + ?) / (visits + 1),
                    longitude = (longitude * visits + ?) / (visits + 1)
                WHERE id = ?
                """,
                [
                    .real(max(0, Double(departure - arrival) / 1000.0)),
                    .integer(departure), .integer(arrival),
                    .real(latitude), .real(longitude), .integer(placeId),
                ]
            )
            return true
        }
    }

    func visits(placeId: Int64, limit: Int) throws -> [VisitRow] {
        var rows: [VisitRow] = []
        try db.query(
            """
            SELECT id, placeId, arrival, departure FROM visit
            WHERE placeId = ? ORDER BY arrival DESC LIMIT ?
            """,
            [.integer(placeId), .int(limit)]
        ) { row in
            rows.append(
                VisitRow(
                    id: row.int64(0), placeId: row.int64(1),
                    arrival: row.int64(2), departure: row.int64(3)
                )
            )
        }
        return rows
    }

    /**
     Every visit there has ever been, reduced to the town it was in and when.

     Joined and read whole rather than grouped in SQL, because what makes a town's figure right is
     the *order* the visits came in - three stops around one town in an afternoon is one visit to
     the town - and that is not something `GROUP BY` can see. ``TownRollup`` does the counting.
     */
    func townStays() throws -> [TownStay] {
        var rows: [TownStay] = []
        try db.query(
            """
            SELECT v.arrival, v.departure, p.locality, p.adminArea, p.countryCode
            FROM visit v JOIN place p ON p.id = v.placeId
            ORDER BY v.arrival
            """
        ) { row in
            let locality = row.optionalText(2)
            rows.append(
                TownStay(
                    town: locality.map {
                        TownKey(
                            locality: $0, adminArea: row.optionalText(3),
                            countryCode: row.optionalText(4)
                        )
                    },
                    arrival: row.int64(0),
                    departure: row.int64(1)
                )
            )
        }
        return rows
    }

    /// The places inside one town, most-visited first - what sits under a town when it is opened.
    func places(in town: TownKey) throws -> [PlaceRow] {
        var rows: [PlaceRow] = []
        try db.query(
            """
            SELECT \(RoamedDatabase.placeColumns) FROM place
            WHERE locality = ? AND IFNULL(adminArea, '') = ? AND IFNULL(countryCode, '') = ?
            ORDER BY visits DESC, totalSeconds DESC
            """,
            [
                .text(town.locality), .text(town.adminArea ?? ""),
                .text(town.countryCode ?? ""),
            ]
        ) { rows.append(self.readPlace($0)) }
        return rows
    }

    /// What a lookup found. Refuses to touch a place somebody has named by hand.
    func setPlaceDetails(
        id: Int64, name: String, locality: String?, adminArea: String?, countryCode: String?
    ) throws {
        try db.run(
            """
            UPDATE place SET name = ?, locality = ?, adminArea = ?, countryCode = ?, named = ?
            WHERE id = ? AND named < ?
            """,
            [
                .text(name),
                locality.map { SQLiteValue.text($0) } ?? .null,
                adminArea.map { SQLiteValue.text($0) } ?? .null,
                countryCode.map { SQLiteValue.text($0) } ?? .null,
                .int(PlaceRow.lookedUp), .integer(id), .int(PlaceRow.namedByHand),
            ]
        )
    }

    /// Marks a place as looked up without a better name, so the backlog does not retry forever.
    func markPlaceLookedUp(id: Int64) throws {
        try db.run(
            "UPDATE place SET named = ? WHERE id = ? AND named < ?",
            [.int(PlaceRow.lookedUp), .integer(id), .int(PlaceRow.lookedUp)]
        )
    }

    func renamePlace(id: Int64, to name: String) throws {
        try db.run(
            "UPDATE place SET name = ?, named = ? WHERE id = ?",
            [.text(name), .int(PlaceRow.namedByHand), .integer(id)]
        )
    }

    func placeCount() throws -> Int {
        try db.scalar("SELECT COUNT(*) FROM place")?.intValue ?? 0
    }

    func visitCount() throws -> Int {
        try db.scalar("SELECT COUNT(*) FROM visit")?.intValue ?? 0
    }

    // MARK: - Odds and ends the app needs to remember

    func metaValue(_ key: String) throws -> String? {
        try db.scalar("SELECT value FROM meta WHERE key = ?", [.text(key)])?.textValue
    }

    func setMetaValue(_ key: String, _ value: String) throws {
        try db.run(
            "INSERT INTO meta (key, value) VALUES (?, ?) "
                + "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [.text(key), .text(value)]
        )
    }

    // MARK: - Wholesale

    func deleteEverything() throws {
        try db.transaction {
            try db.execute("DELETE FROM explored_cell")
            try db.execute("DELETE FROM track_point")
            try db.execute("DELETE FROM daily_stat")
            try db.execute("DELETE FROM visited_place")
            try db.execute("DELETE FROM visit")
            try db.execute("DELETE FROM place")
            try db.execute("DELETE FROM meta")
        }
    }
}

extension RoamedDatabase {
    /**
     Last resort when even an in-memory store will not open.

     SQLite failing to create a database in RAM means something is very wrong with the process, but
     crashing on launch tells the owner nothing useful. This keeps the app up so the message about
     storage can actually be read.
     */
    static func unusable() -> RoamedDatabase {
        // A second attempt on a private temporary file; if that fails too there is nowhere left to go.
        let fallback = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("roamed-fallback-\(UUID().uuidString).sqlite")
        return try! RoamedDatabase(url: fallback)
    }
}
