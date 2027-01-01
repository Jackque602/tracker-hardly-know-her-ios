# Roamed for iOS

An iPhone app that quietly records where you go and burns the fog off a world map as you travel,
so you can see how much of the planet you have actually filled in.

Nothing leaves the phone. There is no account, no server and no analytics — the only network calls
are for map tiles and (optionally) naming the countries you pass through.

This is a port of [Roamed for Android](https://github.com/Jackque602/tracker-hardly-know-her). The
geometry, the fog rules, the atlas and the file formats are the same on both, deliberately and to
the byte: the same `regions.bin` is read by each, and a backup written on one restores on the other.
What differs is everything the platform decides — see [Differences from the Android
build](#differences-from-the-android-build).

## What it does

- **Fog of war map.** The whole world starts covered. Everywhere you have been is cut out of the
  fog, at roughly 300 m resolution, and stays cut out forever.
- **Background tracking.** "Always" location plus the location background mode keeps a subscription
  alive with the screen off, and significant-change monitoring relaunches the app if iOS terminates
  it. The blue status-bar indicator is the honest side of that bargain: it is always obvious when
  the app is recording.
- **Fit to everything.** One button frames the whole of what you have uncovered. It handles the
  antimeridian properly: if you have been to both Tokyo and San Francisco it wraps across the
  Pacific rather than zooming out to the whole planet the long way round.
- **Honest numbers.** Uncovered area in km², percentage of Earth's land and of the whole planet,
  distance travelled, days out, and how much new ground you broke each year.
- **Broken down by continent, country and state.** How much of each place you have actually
  covered, ranked, with the real share of each — 0.4% of Delaware reads as 0.4% of Delaware, not
  as a percentage of the planet. Worked out on the phone from a packaged atlas, so it needs no
  network and covers trips you imported as well as ones it watched.
- **And, in the United States, down to the county and the city.** Open a state and it shows the
  counties and cities inside it with the same honest share of each. Two more packaged atlases,
  still no network.
- **Flights, in blue.** Two fixes far enough apart and fast enough to have been a flight uncover
  the great circle between them — so a long-haul leg draws the arc it really flew, over Greenland
  rather than straight across the map. It counts towards every figure exactly as driven ground
  does; the blue tint and a separate flown-over total are there so you can still tell them apart.
- **Wind the whole map back.** A clock button on the map turns the fog into a timeline: scrub
  across your whole history, step a day, a month or a year at a time, or set it playing forwards or
  backwards at up to four times and watch the world open up as it actually did.
- **Watch a day back.** The last seven days you recorded anything are kept as replays: a dot
  retracing the route with the clock running beside it, at a quarter speed up to four times. Save
  one to your photo library as a video, rendered on the phone.
- **Fill in what it missed, if you say so.** Where the tracker has a fix either side of a hole and
  nothing in between, you can cross it yourself — a straight great circle for a flight, or the
  real driving route from Apple Maps. For a trip it never saw at all, **Settings → Add a journey**
  takes two addresses or coordinates and does the same thing.
- **How many times you went back.** The Places tab counts the spots you actually stop at and how
  many separate times you have turned up at each, with the same figures rolled up by town. Stopping is judged on the shape of the fixes and
  not on dwell time alone, so a queue of traffic, a level crossing and a slow crawl past a shopfront
  do not become places you went. Named from Apple's points of interest where it can be, renameable
  by hand where it cannot.
- **How much of today was new.** New squares uncovered today, the ground that adds up to, and the
  same figure for each of the last thirty days — because the lifetime percentage barely moves and
  the day's number is the one you actually want on the way home.
- **Your data stays yours.** Export a full backup as JSON, the uncovered area as GeoJSON, or your
  trail as GPX. Import a backup to merge an old phone's map into this one — including an Android
  phone's.
- **Rescue a trip it missed.** Import a Google Maps Timeline export or a GPX from any other
  tracker, and the ground it covers gets uncovered as if the app had been watching. The Timeline
  reader is deliberately structural rather than tied to one schema, because Google has changed
  that file's shape several times.

## Building it

You need Xcode 16 or newer and an iPhone running iOS 17 or newer.

```bash
open Roamed.xcodeproj        # then ⌘R
swift test --package-path Core   # the maths, no simulator needed
```

The project is a single app target plus a local Swift package, `Core`, which Xcode resolves from
the checked-in path — there is nothing to fetch and no `pod install` step. `project.yml` is an
[XcodeGen](https://github.com/yonaskolb/XcodeGen) spec kept alongside the project as the readable
description of what it contains; the checked-in `Roamed.xcodeproj` is what actually builds, and
`xcodegen generate` is only there to rebuild it if it is ever damaged.

### Running it on your own phone

There is no App Store build and there is unlikely to be one: the app asks for always-on location
for something Apple would reasonably call a novelty, and the review conversation is not worth
having. Install it the way you would any app you built yourself — sign it with your own Apple ID in
Xcode's Signing & Capabilities and run it on your device. A free account's provisioning profile
expires after seven days, so a paid developer account is worth it if you intend to leave it
running; either way the app's data survives a reinstall of the same bundle identifier, and
**Settings → Export backup** survives anything.

Unlike the Android build, there is no signing-key trap here: iOS identifies an app by its bundle
identifier and provisioning, so rebuilding and reinstalling never wipes your map. The one thing
that does is deleting the app.

## How the fog actually works

The world is divided using the standard Web-Mercator tile grid at **zoom 17** — about 305 m across
at the equator, 195 m at 50° latitude. A cell is either uncovered or it is not; there is no partial
state. That single decision is what keeps a decade of tracking down to a few hundred thousand rows
instead of millions of GPS points.

When a fix arrives:

1. **Fixes that are too vague are dropped** (default: worse than 150 m accuracy).
2. **Jitter is ignored.** A stationary phone wanders tens of metres between readings. Until you have
   moved further than roughly the accuracy of the fix, the previous position stays the anchor, so
   the odometer does not climb while the phone sits on a table overnight.
3. **Every cell the accuracy circle touches is uncovered** — not just the one you stand in.
4. **Consecutive fixes are joined up.** At 100 km/h with a fix every 25 seconds you move 700 m
   between readings, so the segment between them is walked at half-cell steps and uncovered too.
   Gaps longer than 25 km, or longer than ten minutes, are treated as a flight, a tunnel or a
   glitch, and are *not* drawn — the map should not invent a line across the Atlantic.

Area is computed exactly rather than approximated: a Mercator cell is a lat/lon rectangle, whose
spherical area is `Δlon · R² · (sin φ_north − sin φ_south)`. Summing every cell in the grid
reconstructs the sphere between ±85.05° to within a rounding error, which is what `TileMathTests`
asserts.

**One caveat, stated plainly:** because a cell is all-or-nothing, walking 50 m down a street
uncovers a whole 300 m square. Uncovered area therefore flatters you at walking pace. It is
consistent, so progress over time is meaningful, but it is not a survey.

### Drawing it

The fog is one `MKOverlay` covering the world, and one blend mode: fill the tile with fog, then
erase the uncovered cells with `.clear`. Drawing the *holes* is what makes it cheap — there are
always far fewer uncovered cells on screen than pixels to cover.

`MKMapPoint` is Web Mercator scaled to 2²⁸ across, which is the same projection the fog grid uses,
so a stored cell at zoom z is exactly `2^(28 − z)` map points square. Turning a cell into something
MapKit can draw is a multiplication and nothing else — no trigonometry, no rounding, and no chance
of the fog drifting off the map it is covering.

Cells are drawn at their true size on the ground, so the cleared area shrinks as you zoom out
exactly like every other feature on the map. A city you have walked stays city-shaped at every zoom
rather than swelling into a square the size of a county.

Below about map zoom 10 a single cell is smaller than a pixel, so the index collapses cells to
whichever zoom keeps them around two points across — at that size, collapsing changes nothing you
can see. `ExploredIndex` keeps the set bucketed by z10 ancestor for zoomed-in queries and memoises
collapsed copies for zoomed-out ones, so the overlay gets a bounded list either way.

There is one further guard: if a single tile somehow contains more than 12,000 cells, the overlay
drops a zoom level rather than dropping frames. That takes an area so densely covered that the
coarser square is nearly full anyway, so it costs a point or two of accuracy and saves the frame
rate.

## Layout

```
Core/       A plain Swift package. Tile maths, the fog engine, the explored-cell index,
            statistics, the region atlas, the viewport arithmetic and the
            backup/GPX/GeoJSON formats. No UIKit, MapKit or CoreLocation, so it is
            unit-tested with `swift test` and needs no simulator.
Roamed/     Everything iOS: SQLite storage, the CoreLocation tracker, and a SwiftUI
            interface over an MKMapView.
tools/      The scripts that build the region atlases from public boundary data, and the
            one that draws the app icon. Run by hand; their output is committed, and the
            atlas is the same file the Android build ships.
```

Keeping the geometry in a separate package is deliberate, and is the same split the Android build
makes: the parts most likely to be subtly wrong are the parts that can be tested in a second.

## The icon

The icon is the app's own idea rather than a picture of a map: a dark field, a staircase of grid
squares cut out of it, and an amber trail through them ending where you are now. The squares are
there because Roamed does not uncover smooth shapes — it uncovers a grid, about 300 m to a square,
and the stepped edge that leaves behind is the thing that makes the map look like Roamed's and
nobody else's. Smoothing it away would have drawn a running app.

It is generated rather than drawn, and committed like the atlases are:

```
python3 tools/make_app_icon.py --out Roamed/Assets.xcassets/AppIcon.appiconset/AppIcon.png
```

Everything in it is a distance field from one spline, which is where the clean edges, the rounded
corners and the glow all come from without a drawing library. The same run produces the same bytes,
so regenerating it is a no-op in `git diff` unless something in the script actually changed.

Two things about it are constraints rather than taste. The file is RGB with no alpha channel at all,
because the App Store rejects an icon that has one. And both ends of the trail are kept well inside
the tile: iOS masks icons to a rounded superellipse that eats about a fifth of each corner, and the
dot marking where you are now is the one element that would be missed if it were clipped — the
script's own check confirms no part of it falls outside that mask.

iOS 18 derives the dark and tinted variants of an icon automatically. The tinted one is a greyscale
rendering, so the teal squares and the amber trail flatten towards each other; if that bothers you,
add a purpose-built greyscale image to the `AppIcon.appiconset` with a `"tinted"` appearance rather
than letting it be derived.

## Flights

A transatlantic crossing uncovers well over a thousand square kilometres — several times what a
year of walking does. Flown ground is marked as its own thing from the moment it is recorded — a
`source` column on every cell, a blue wash on the map, its own line in the stats — but it counts
towards every figure the same as driven ground, the continent, country and state counts included.
Uncovered is uncovered; the tint is there to tell you how, not to dock you for it.

Recognising a flight is deliberately hard to trigger, because the cost of getting it wrong is a
great-circle ribbon hundreds of kilometres long across ground nobody visited. Two fixes count as a
flight only if they are **at least 150 km apart** *and* imply an average of **at least 90 m/s**
(324 km/h) *and* stay under the existing 305 m/s glitch ceiling. The competing explanation — the
tracker was suspended for an hour while you drove — fails that comfortably, because an hour of
driving covers a hundred kilometres, not a thousand. So does every scheduled train on earth, the
fastest of which averages about 270 km/h.

Two other rules keep it honest:

- **Ground beats air, always.** Land somewhere and the squares the flight painted around the
  airport are reclassified as travelled on your first fix there. It never goes the other way —
  flying over somewhere you have already walked should not restyle it as flown.
- **The great circle is the path.** Interpolating in flat lat/lon would run London to Los Angeles
  across the middle of the Atlantic. The tracer walks the sphere, so the arc goes where the
  aircraft goes.

Turn the whole thing off under Settings → Recording if you would rather flights left the map alone.

## Counting continents, countries and states

Working out which country a square is in would normally mean a point-in-polygon test against a few
million vertices, or a network call. Neither suits an app that has to do it for every square you
have ever uncovered, offline, while you scroll.

So the world's borders are drawn *once*, ahead of time, onto the very same Web Mercator grid the
fog uses — at z12, about 10 km per square — and stored run-length encoded, one row at a time. That
is `Core/Sources/RoamedCore/Resources/regions.bin`: 4,822 regions and about a megabyte, byte for
byte the file the Android build reads. A lookup is then a bit-shift to get from a fog square to an
atlas square and a binary search along one row.

Two consequences worth knowing:

- **Borders are only accurate to about 10 km.** Somewhere within a few kilometres of a state line
  can be credited to the wrong side of it. Nothing about the fog itself is affected — only which
  region its area is counted under.
- **Percentages are measured against true boundary areas, not against the grid.** If the
  denominator were the atlas squares, any region smaller than one square would read as fully
  explored the moment you clipped its corner. The generator computes each region's real geodesic
  area instead, and the displayed share is capped at 100% so a coarse coastline cannot push a small
  island past it.

Countries roll up into continents and states roll up into countries, so the three sets of numbers
nest. Russia is counted as Asia: the source data files all of it under Europe, which would hand
Europe thirteen million square kilometres of Siberia and make "how much of Europe have I seen"
meaningless. States are whatever each country calls its first-level divisions, which is why the
United States contributes fifty and the United Kingdom contributes two hundred and thirty-two.

Rebuilding the atlas (only needed to change the resolution or the source data):

```
python3 tools/build_region_mask.py --zoom 12 \
    --countries ne_50m_admin_0_countries.geojson \
    --subdivisions ne_10m_admin_1_states_provinces.geojson \
    --out Core/Sources/RoamedCore/Resources/regions.bin
```

## Replaying a day

The **Days** tab lists the last seven days that have any fixes in them and plays any of them back.

A day is mostly holes — parked, asleep, indoors — so the replay takes them out. The timeline is the
legs of actual movement laid end to end, and a gap between them is a cut rather than a wait;
otherwise you would watch a stationary dot for twenty-two hours. A whole day's movement takes
thirty seconds at 1×, whatever it amounts to, and the speed buttons scale that. The caption under
the controls says what that works out to against real time, usually several hundred ×.

Where the replay breaks the line, it breaks it for exactly the reason the fog refuses to fill
ground in: `isOneLeg` decides both. If the two ever disagreed, the animation would be drawing a
route the map had left fogged.

**Save this day to Photos** renders the replay as an H.264 video and adds it to the photo library.
The map behind it is one `MKMapSnapshotter` image, every fix is projected onto it once, and the
frames are drawn straight into the writer's pixel buffers — all on the phone, with nothing
uploaded. The app asks for add-only photo access, which is the only thing it needs: it never reads
the library.

### Crossing a gap

A gap worth offering to fill is one where you went somewhere and nobody watched. A phone on a desk
emits almost nothing once the displacement filter has had its way, so most holes in a day are
someone standing still — metres apart and hours long. Those are listed as nothing at all; only
gaps of more than 250 m get the buttons.

| | what it draws | how it is recorded |
| --- | --- | --- |
| **Straight line** | the great circle, the way a flight actually goes | flown — tinted blue, like any other flight |
| **By road** | the driving route Apple Maps returns | travelled, like any other drive |

This is the one place the app will uncover ground it did not watch, and it is worth being plain
about why that is not a contradiction. The fog's whole position is that it will not *invent* a
route between two fixes — a line it drew by itself would be a claim about a journey nobody
recorded. Being told by the person who was actually there is a different thing. So nothing happens
unless you press one of those two buttons, and the ground is then written exactly as a recorded
journey's would be, dated to when the gap began.

Road routing needs a connection and will not cross an ocean; a transatlantic gap comes back as a
failure rather than a nonsense road, which is the right answer, because the straight line is what
a flight is.

### A journey it never saw at all

A gap needs a fix either side of it, so a trip taken with the app shut has no gap to fill.
**Settings → Add a journey → Connect two places** takes the two ends directly. Either box accepts
an address or a place name, or a coordinate pair — `39.9626, -76.7277`, `39.9626 N, 76.7277 W` and
`geo:39.9626,-76.7277` all read the same. Anything that is not a coordinate pair goes to the
geocoder.

Deciding which is which is stricter here than when reading somebody else's export, and has to be.
The importers hunt for anything coordinate-shaped anywhere in a string, because a Timeline file
buries coordinates in fields nobody can predict. Turn that on a typed address and `Apt 2, 3 Main
Street` parses as two degrees north, three degrees east — the Gulf of Guinea — and the first you
would know of it is a stripe uncovered off the coast of Ghana. So in this box the *whole* line has
to be a coordinate pair or it is an address. That rule is `LocationQueryParser`, and it is tested.

Both ends are resolved, and for a road journey the route is fetched, *before* you are asked to
confirm: the dialog shows what the geocoder actually matched and how far it really is. A typo
geocodes to somewhere perfectly real, so seeing the names come back is the only guard there is.

These squares are dated to the moment you add them, because nobody knows when you went and the
year a square was first seen is what the per-year figures are built from.

One thing that will catch you out: all of this reads the raw fixes, and **Settings → Your data →
Keep raw fixes for** governs how long those live. Set it to "don't store" and there is nothing to
replay — the Days tab says so rather than sitting empty. The uncovered map is kept forever either
way.

## Winding the whole map back

The fog only ever grows, which makes it a poor record of *when*. Everything you uncovered in 2021
looks exactly like everything you uncovered last Tuesday. The clock button on the map fixes that: it
turns the whole fog into a timeline you can scrub, step and play, forwards or backwards, from the
first square you ever uncovered to the most recent.

The slider crosses your entire history, which on a few years of tracking is about a week to the
pixel — fine for finding roughly when, useless for watching a fortnight fill in. So the arrows either
side step by a unit you choose, a day, a month or a year, and ⏪ and ⏩ set it running at a quarter
speed up to four times. The date and the running totals above the slider are for the moment on
display, not for today.

**How it is fast.** The map draws whatever is in an index of uncovered squares, so winding time back
is a matter of putting the right squares in one. Rebuilding that index for each moment would mean a
pass over every square you have ever uncovered — hundreds of thousands of them — for every frame of
a drag. Instead the squares are sorted by when they first appeared, once, and the index holds a
*prefix* of that list: moving through time moves the end of the prefix, and a step costs only the
squares that actually appeared or disappeared. Measured on a simulated six years and 400,000
squares:

| Step | Squares moved, average | Worst |
| --- | --- | --- |
| A day | 182 | 314 |
| A month | 5,479 | 8,343 |
| A year | 66,666 | 96,359 |
| Start to end in one jump | — | 400,000, once |

A year at a time on a dense map is the one step that has real work to do, and a year-by-year run is
over in a few seconds because there are only ever a handful of years to walk. Finding where in the
list a moment falls is a binary search — nineteen comparisons on that map — so the slider itself
costs nothing at all.

**What it is not.** It is a snapshot, taken when you open the panel. Fixes arriving while you scrub
do not appear; the map catches up the moment you close it. A map that was both winding backwards and
keeping up with you would have to be two maps, and the snapshot is the honest way to say so. The
second copy of your squares that makes the scrubbing smooth is built when the panel opens and thrown
away when it shuts, because nothing should be paying for it while nobody is looking.

Two smaller honesties. Squares from an import whose file carried no timestamps are shown at every
moment and the panel says how many there are — nothing records when they were crossed, so there is
no moment at which they can be said to appear. And a square that was flown over and later driven
through is tinted by what it is *now*, at every moment, because the database records that a square
was promoted from flown to travelled but not when.

## Counties and cities

Opening a state shows the counties and cities inside it. Those come from two further atlases, in
the same format and read by the same decoder, because neither tier fits in the first one.

**They are separate files because the resolutions have to differ.** A county is about 1,600 km²,
which is some twenty-nine squares of the z12 grid the world atlas uses — fine as it is. A city is
not: the median American urban footprint is 30 km², and a z12 square is 56 km². Drawn on that grid
a city would be handed every fog cell for miles around it and read as fully explored after one
drive past the airport. So cities get their own grid at z15, where a square is about 0.9 km² and a
median city is thirty-odd of them.

| | squares across | file | what it holds |
| --- | --- | --- | --- |
| `regions.bin` | z12 | 952 KiB | 7 continents, 242 countries, 4,573 states |
| `counties-us.bin` | z12 | 249 KiB | 3,143 US counties, parishes and boroughs |
| `cities-us.bin` | z15 | 96 KiB | 469 named US urban footprints |

`regions.bin` is deliberately left alone rather than grown a fourth tier. It is shared byte for
byte with the Android build, and that app's reader rejects region kinds it does not recognise — so
adding one would blank out its statistics entirely. The detail files instead repeat, inside
themselves, the states their localities belong to, carrying the same `US-PA`-style codes. That
code is the only thing the three files share; each numbers its own regions from zero.

Four things are worth knowing before reading the numbers:

- **The United States only, so far.** Counties come from the US Census and cities from Natural
  Earth's named places. Everywhere else a state simply has nothing underneath it, and shows no
  disclosure arrow rather than an empty one.
- **A city is its built-up footprint, not its city limits.** Natural Earth draws urban extent, so
  "Harrisburg" takes in the suburbs and comes to 396 km² rather than the 31 km² inside the city
  line. It is a real thing to measure and it is not the thing on the road sign.
- **Only the cities anyone would name.** The footprints themselves are anonymous — 11,878
  unnamed blobs — so each is named after the largest populated place sitting inside it. That
  yields the ones you would recognise, a median of nine per state, and none of the small towns.
- **A city that sprawls across a state line is cut at it.** Philadelphia's footprint reaches well
  into Delaware and New Jersey; left alone, walking around Christiana would have been credited to
  a Pennsylvania city, which is the same ground counted under two places that do not contain one
  another. The part in the next state along is counted there and not here, and the city's own area
  shrinks with it so it can still reach 100%.

Rebuilding them:

```
python3 tools/build_locality_mask.py counties --zoom 12 \
    --counties geojson-counties-fips.json \
    --subdivisions ne_10m_admin_1_states_provinces.geojson \
    --regions Core/Sources/RoamedCore/Resources/regions.bin \
    --out Core/Sources/RoamedCore/Resources/counties-us.bin

python3 tools/build_locality_mask.py cities --zoom 15 \
    --urban ne_10m_urban_areas.geojson \
    --places ne_10m_populated_places.geojson \
    --subdivisions ne_10m_admin_1_states_provinces.geojson \
    --regions Core/Sources/RoamedCore/Resources/regions.bin \
    --out Core/Sources/RoamedCore/Resources/cities-us.bin
```

## Places you keep going back to

The map says where you have been. It cannot say that you went to the same warehouse eleven times,
because a square uncovered in March looks exactly like a square uncovered in March and then again
every Tuesday since. The **Places** tab is the other half of that: a ranked list of the spots you
actually stop at, with how many separate times you have turned up and how long you have spent there
in total.

Nothing new is recorded for this. It is read back out of the raw fixes you already have, which
means it works on imported trips and on the history you had before the feature existed — open the
tab and the first scan walks your whole backlog.

**What counts as a stop.** At least five minutes inside about a hundred metres. That excludes
traffic lights and level crossings, and includes a twenty-minute pickup at a loading dock. A fix
joins the stop if it is within the radius of the running centre of the fixes so far, so a stop
drifts with you across a car park instead of being cut in two at the edge of a circle pinned to
wherever you first stood still.

**Stopping somewhere and driving past it are not the same thing, and dwell time alone cannot tell
them apart.** Five minutes inside a hundred metres is also what a queue of traffic looks like. Worse,
because the centre of a stop moves with its own fixes, a slow enough crawl would be followed down
the road for as long as it lasted: seventeen minutes of stop-start traffic reads as one arrival,
centred a hundred metres up the carriageway, and gets filed under whichever business happened to be
nearest. So a run of fixes has to clear three more bars before it is called a place you went:

| | What it asks | What it catches |
| --- | --- | --- |
| Drift | No fix further than 240 m from the one that started the stop | A crawl being followed indefinitely by a centre that keeps moving with it |
| Straightness | Either it ended within 60 m of where it began, or it covered at least twice as much ground as the gap between its two ends | Traffic, a level crossing, a ferry queue, a slow walk along a seafront — all of which end up down the road from where they started, having gone there directly |
| Speed | Not every fix reporting a vehicle's speed, where enough of them reported one at all | Circling a car park looking for a space, which ends where it began and so passes the straightness test |

The straightness test is the one that does the work, and the reason it is a ratio rather than a
distance is the case it has to let through: somebody pottering around a shop for twenty minutes
covers far more ground than a queue of traffic does. What separates them is not how far they walked
but whether they ended up where they came in. The speed test is only ever asked when CoreLocation
volunteered a speed, which it declines to do for a phone sitting still and which an imported GPX
never carries at all — so most of the time it goes unasked, and a stop is judged on its shape alone.

One side effect worth knowing: the crawl immediately *before* you park is part of arriving, so it
gets taken into the stop, and that drags the stop's reported centre back down the road by a few tens
of metres. It stays well inside the merge radius below, so it is the same place either way, and
every subsequent visit pulls the centre closer to the truth.

**A visit ends when you are seen to leave, and only then.** This is the one decision in the whole
feature worth arguing about, so: a silence in the recording is not a departure. A phone sitting on
a bedside table emits almost nothing — the radio is asleep, nothing moved, and there is no reason
to wake it. If a gap in the fixes ended a visit, every night at home would read as two visits, or
five, depending on how restless the hardware felt. So it waits to see you somewhere else. The cost
is the mirror of that: if you drive out and back during a recording blackout, the app never saw you
leave and counts one visit instead of two. Undercounting what it did not witness is the honest
direction for that error to point.

One fix beyond the radius is tolerated if the next one is back inside it. A single wild fix half a
mile away is noise, not a trip to the shops. Two in a row, and you left.

A visit still in progress is held back rather than guessed at — proving a departure needs a later
fix, so the last fix you have is always unjudgeable. The scan remembers where it got to and picks
up from exactly there next time, and the unique index on `(place, arrival)` means re-reading the
same stretch of fixes cannot double-count the visit that straddles the seam.

**Places are wider than stops.** Two stops merge into one place within 170 m of each other, wider
than the 120 m used to find the stop in the first place. A fulfilment centre with four dock doors
and a staff car park is one place you visit, not four places you visit a quarter as often.

**Names arrive late and can be overruled.** A new place is listed by its coordinates until the
phone has a moment to ask Apple what is there: a points-of-interest search for the name of the
business, and a reverse geocode for the town, state and country. The lookups are deliberately slow
and throttled — twenty-five per visit to the tab, a beat between each — because Apple rate-limits
both and a tracker that asked on every stop would be cut off by lunchtime. No connection means no
name, and the coordinates stay. Rename anything yourself and that is final: a place you have named
by hand is marked as such and no later lookup will overwrite it.

**What it cannot tell you.** Which unit of a flat you visited, or which shop in a mall — a hundred
metre radius on a GPS fix does not resolve that, and the points-of-interest search returns whatever
business is nearest the centre of the stop. It is right about the Amazon warehouse in Middletown
and right about the Delbrook apartments; it will not promise you apartment 4B.

Visits outlive the fixes they were found in. **Settings → Your data → Keep raw fixes for** prunes
the fixes, but a counted visit is its own record and stays. The exception is "don't store": with
nothing kept there is nothing to scan, and the tab says so rather than sitting empty.

### Towns, rolled up from the stops

The same tab has a **Towns** tier: Middletown, DE rather than the warehouse in it. It is built
entirely out of the stops and never out of the map, and that is the whole point. The fog knows every
town the road went through, and going through a town is not going to it — counting uncovered ground
would credit you with every village on the way to the airport.

**A visit to a town is not the same number as the stops you made in it, and both are worth having.**
Running three errands around one town in an afternoon is one visit to the town and three visits to
places in it. A town that counted stops would say somebody who does all their shopping in one place
goes there far less often than somebody who spreads it over three, which is exactly backwards.

So a visit to a town is a *run* of stops in it, and two things end a run. The first is being seen
somewhere else, which is the same rule the places themselves use. The second is a gap of more than
six hours — and this is the one place in the app where silence does count as leaving. It has to.
``VisitDetector`` refuses to read a gap in the recording as a departure, for good reasons set out
above, but a town where you only ever make one kind of stop would then collapse into a single
unending visit: eleven mornings at the same warehouse reading as one visit to Middletown. Six hours
puts the warehouse at nine and the restaurant up the road at seven on the same evening out, and the
same two stops a day apart on two different ones.

Somewhere with no town known for it — a place Apple has not answered for yet, a lay-by that has no
town — is stepped over rather than counted as somewhere else. It says nothing either way about
whether you left, so the run carries straight on past it. It is not counted as a town of its own
either, which is why the Towns tier can be emptier than the Places one, and much emptier until the
name lookups have caught up.

Two towns of the same name in different states are two towns. There is a Middletown in Delaware and
a Middletown in New York, and they are not the same place; the town is keyed on its name, its state
and its country together.

Open a town to see which places in it you stopped at, ranked the same way.

## How much of today was new

The lifetime total barely moves. 0.41% of Earth's land is 0.41% tomorrow as well, which is no
answer at all to the only question worth asking on the way home: was the long way round worth
taking? So the top of the **Stats** tab says how many grid squares today has uncovered that nothing
had ever reached before, with the ground that adds up to and the distance behind it, and under the
regional breakdowns there is the same figure for each of the last thirty days. The **Days** tab
carries it too, beside each day you can replay.

It shows a zero rather than disappearing on a day spent on familiar roads. Zero is the honest
answer there, and a missing row reads as a bug.

**It is counted from when each square was first uncovered, not from a running tally kept as the day
went along.** The database has both — there is a per-day counter that live tracking increments — and
they disagree, because that counter only ever knew about fixes arriving in real time. Import a
Timeline export and the squares are correctly dated to the day you actually crossed them, years ago,
but no day's counter ever hears about it. Reading it back off the squares themselves is right about
imports, right about gaps you filled in by hand, and right about every day on record rather than
only the days since this was written.

The query is the reason the figures stop at thirty days. Grouping by local date is something no
index can help with, so the index on when a square was first seen has to do the narrowing instead,
and it is given a floor of thirty days back. A decade of squares read in full to show the last month
would make opening the tab a visible wait.

## Differences from the Android build

Everything in `Core` is a faithful port, tested against the same assertions. Everything above it had
to be rebuilt on what iOS actually offers, and these are the places where the two apps genuinely
behave differently.

| | Android | iOS |
| --- | --- | --- |
| Map | OpenStreetMap tiles through osmdroid | MapKit |
| Background recording | A foreground service with a permanent notification | "Always" authorisation plus the `location` background mode, with significant-change monitoring to survive termination |
| Storage | Room | SQLite directly, same schema and same column names |
| Settings | DataStore | `UserDefaults` |
| Place names | `Geocoder` | `CLGeocoder` |
| Car screen | Android Auto | Not shipped — see below |
| Map styles | Standard, Topographic | Standard, Satellite, Hybrid |

**Why MapKit rather than OpenStreetMap.** The Android build points osmdroid at the public OSM tile
servers and identifies itself properly, as their usage policy requires. Doing the same here would
mean a second tile stack, a second disk cache and a second chance to get that policy wrong, for a
map that iOS already draws well and for free. If you would rather have OSM tiles, an `MKTileOverlay`
below the fog is about thirty lines — but read the [tile usage
policy](https://operations.osmfoundation.org/policies/tiles/) first, and point it at your own server
if the app is going to see any real use.

**Why there is no "check position every N seconds" in the same sense.** CoreLocation pushes fixes as
the hardware produces them rather than being polled. The interval setting throttles what the app
*accepts*, and "Only after moving" becomes the `distanceFilter`, which is what actually lets the
radio sleep. The two settings together do the same job as the Android pair; only the mechanism moved.

**Why there is no CarPlay screen.** Drawing a map on a car screen needs the
`com.apple.developer.carplay-maps` entitlement, which Apple grants by application and only to
navigation apps. It cannot be self-signed, so a sideloaded build cannot have one, and no amount of
code here changes that. The pixel arithmetic a car screen would need is nevertheless ported and
tested — `Viewport` in `Core`, with no MapKit in it — so if that entitlement ever arrives, the part
that is hard to check is already checked.

**Why the geocoder is asked even less often than on Android.** Apple rate-limits reverse geocoding
per app, and a tracker that asked on every fix would be throttled into uselessness within the hour.
It asks at most once per ~150 km square, and no more than once every thirty seconds. It is entirely
best effort: no network, no answer, no problem, and the country count is the only thing that misses
out.

## Settings worth knowing

| Setting | Default | What it trades |
| --- | --- | --- |
| Check position every | 25 s | Battery against how finely a fast journey is recorded |
| Only after moving | 20 m | The radio stays asleep while you sit still |
| Use GPS | on | Off leans on WiFi and cell towers, which cannot locate you away from towns |
| Reveal radius | 120 m | How generously a fix uncovers around itself |
| Ignore fixes worse than | 150 m | Rejecting rubbish fixes against missing indoor ones |
| Keep raw fixes for | 365 days | Storage. The uncovered map is kept forever regardless |

## Permissions

- **Location, "While Using the App"** — the entire point of the app. iOS insists this is asked for
  first and on its own.
- **Location, "Always"** — required to keep uncovering with the screen off. The app only offers this
  prompt once the first has been granted, because iOS silently ignores it otherwise.
- **Precise location** — without it the map fills in as a vague blur hundreds of metres wide, which
  is not a record of where you went.

There is no notification permission to grant: iOS shows the blue location indicator itself, and the
app asks for nothing else.

## Attribution

Map data is drawn by MapKit and is © Apple and its data providers.

Borders, country names, state names, urban footprints and city names come from
[Natural Earth](https://www.naturalearthdata.com), which is in the public domain.

US county boundaries come from the [US Census Bureau](https://www.census.gov/geographies/mapping-files/time-series/geo/cartographic-boundary.html)
cartographic boundary files, which are also in the public domain.
