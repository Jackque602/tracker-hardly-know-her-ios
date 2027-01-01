import Foundation

/// One uncovered square, and when it was first uncovered.
public struct TimedCell: Equatable, Sendable {
    public let key: CellKeyValue
    /// Epoch milliseconds. Anything at or below zero means nobody knows, and is handled apart.
    public let firstSeen: Int64
    /// Whether this square has only ever been flown over, which is what the blue tint is for.
    public let flown: Bool

    public init(key: CellKeyValue, firstSeen: Int64, flown: Bool = false) {
        self.key = key
        self.firstSeen = firstSeen
        self.flown = flown
    }

    public var isDated: Bool { firstSeen > 0 }
}

/**
 The fog as it stood at any moment you care to name.

 The map draws whatever is in an ``ExploredIndex``, so winding time back is a matter of putting the
 right squares in one. The naive way round - rebuild the index for each moment - costs a pass over
 every square you have ever uncovered, which on a well-travelled map is hundreds of thousands of
 them, for every frame of a drag.

 So the squares are sorted by when they were first uncovered, once, and the index holds a *prefix*
 of that list. Moving through time moves the end of the prefix: the cost of a step is the number of
 squares that actually appeared or disappeared, not the number that exist. Scrubbing a day at a time
 touches a day's worth; a jump from one end of a decade to the other is a single pass, and that is
 the worst this can do.

 Undated squares - an import whose file carried no timestamps - are held outside the timeline and
 shown at every moment. There is no honest alternative: nothing says when they were crossed, so
 there is no moment at which they can be said to appear.

 `@unchecked Sendable` describes a handover rather than shared access. One of these is built where
 the database is, passed to whoever is showing it, and never referred to again by its maker; the two
 indexes inside it are thread-safe in their own right, and the prefix is only ever moved by the one
 context that now owns it.
 */
public final class FogHistory: @unchecked Sendable {

    /// What the map reads. Contains exactly the squares uncovered at or before ``shownTime``.
    public let index: ExploredIndex
    /// The flown-over subset of ``index``, on the same terms.
    public let airIndex: ExploredIndex

    /// Squares with no date at all. They are in ``index`` throughout, and counted in every total.
    public let undatedCount: Int

    /// Sorted by `firstSeen`. The index holds `dated[0..<cut]`, plus every undated square.
    private let dated: [TimedCell]
    private var cut: Int

    public private(set) var shownTime: Int64

    /**
     Builds the timeline and winds it to the end, so the first thing shown is the map as it is now.

     Winding to the end means putting every square in the index up front, which is one pass - the
     same work loading the fog costs in the first place. Everything after it is incremental.
     */
    public init(cells: [TimedCell], zoom: Int = RevealZoom.z) {
        index = ExploredIndex(zoom: zoom)
        airIndex = ExploredIndex(zoom: zoom)

        let undated = cells.filter { !$0.isDated }
        undatedCount = undated.count
        dated = cells.filter(\.isDated).sorted { $0.firstSeen < $1.firstSeen }

        _ = index.addAll(undated.map(\.key))
        _ = airIndex.addAll(undated.filter(\.flown).map(\.key))

        cut = 0
        shownTime = dated.first?.firstSeen ?? 0
        show(asOf: end)
    }

    public var isEmpty: Bool { dated.isEmpty }

    /// When the first dated square was uncovered. Zero if there are none.
    public var start: Int64 { dated.first?.firstSeen ?? 0 }

    /// When the last one was.
    public var end: Int64 { dated.last?.firstSeen ?? 0 }

    /// How many squares are showing, undated ones included.
    public var shownCount: Int { cut + undatedCount }

    /// The area showing, in square metres - the honest figure for the moment on display.
    public var shownAreaSquareMeters: Double { index.areaSquareMeters }

    /**
     Shows the fog as it stood at `time`.

     Cheap in proportion to how far it moved, and in particular free when it did not move at all:
     a slider drag that lands on the same day twice does no work the second time.
     */
    public func show(asOf time: Int64) {
        let target = FogHistory.countAtOrBefore(dated, time)
        if target > cut {
            let arriving = dated[cut..<target]
            _ = index.addAll(arriving.map(\.key))
            _ = airIndex.addAll(arriving.lazy.filter(\.flown).map(\.key))
        } else if target < cut {
            let leaving = dated[target..<cut]
            _ = index.removeAll(leaving.map(\.key))
            // Removing a square the air index never held is a no-op, so it does not need sifting.
            _ = airIndex.removeAll(leaving.map(\.key))
        }
        cut = target
        shownTime = time
    }

    /// How many squares had been uncovered by `time`, undated ones excluded.
    public func datedCount(asOf time: Int64) -> Int {
        FogHistory.countAtOrBefore(dated, time)
    }

    /**
     The index of the first square uncovered *after* `time`, which is also how many came before it.

     A plain upper bound, written out rather than borrowed, because the standard library has no
     binary search and a linear scan here would undo the whole point of the prefix.
     */
    static func countAtOrBefore(_ cells: [TimedCell], _ time: Int64) -> Int {
        var low = 0
        var high = cells.count
        while low < high {
            let middle = low + (high - low) / 2
            if cells[middle].firstSeen <= time {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}
