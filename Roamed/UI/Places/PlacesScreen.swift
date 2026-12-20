import SwiftUI
import RoamedCore

@MainActor
final class PlacesViewModel: ObservableObject {

    @Published private(set) var places: [PlaceRow] = []
    @Published private(set) var towns: [Town] = []
    @Published private(set) var loading = true
    @Published private(set) var working = false
    @Published private(set) var totals: (places: Int, visits: Int) = (0, 0)

    private let exploration: ExplorationRepository
    private var namingTask: Task<Void, Never>?

    init(exploration: ExplorationRepository) {
        self.exploration = exploration
    }

    /// How many unnamed places are looked up before the backlog is left for next time.
    private static let namesPerVisit = 25

    /// Both services rate-limit, and a tracker that hammers them gets throttled into uselessness.
    private static let pauseBetweenLookups: UInt64 = 1_200_000_000

    func refresh() async {
        working = true
        _ = await exploration.scanForVisits()
        await reload()
        loading = false
        working = false
        startNaming()
    }

    func stopNaming() {
        namingTask?.cancel()
        namingTask = nil
    }

    private func reload() async {
        places = await exploration.places()
        towns = await exploration.towns()
        totals = await exploration.placeTotals()
    }

    /**
     Works through the places that have no name yet, slowly and one at a time.

     Slowly because Apple throttles both the points-of-interest search and the geocoder per app,
     and a burst gets the lot refused. One at a time because each answer is worth showing as soon
     as it arrives rather than after the whole backlog has drained.
     */
    private func startNaming() {
        guard namingTask == nil else { return }
        namingTask = Task { [weak self] in
            for _ in 0..<PlacesViewModel.namesPerVisit {
                guard !Task.isCancelled, let self else { return }
                guard let place = await self.exploration.placesNeedingNames(limit: 1).first else {
                    return
                }
                let found = await PlaceLookup.describePlace(
                    latitude: place.latitude, longitude: place.longitude
                )
                guard !Task.isCancelled else { return }
                await self.exploration.nameFound(
                    placeId: place.id, name: found.name, locality: found.locality,
                    adminArea: found.adminArea, countryCode: found.countryCode
                )
                await self.reload()
                try? await Task.sleep(nanoseconds: PlacesViewModel.pauseBetweenLookups)
            }
        }
    }
}

/// Which tier the Places tab is showing. Places is the default: it is the finer-grained answer.
private enum PlaceTier: String, CaseIterable, Identifiable {
    case places = "Places"
    case towns = "Towns"

    var id: String { rawValue }
}

/**
 Everywhere you have stopped, ranked by how often.

 A visit is an arrival and a stay - the app's word for having gone somewhere rather than past it.
 Driving through a town is not a visit to it; parking there for twenty minutes is.
 */
@MainActor
struct PlacesScreen: View {

    @EnvironmentObject private var settingsStore: SettingsStore
    @StateObject private var viewModel: PlacesViewModel
    @State private var tier: PlaceTier = .places

    private let container: AppContainer

    init(container: AppContainer) {
        self.container = container
        _viewModel = StateObject(
            wrappedValue: PlacesViewModel(exploration: container.exploration)
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.loading {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.places.isEmpty {
                    empty
                } else {
                    VStack(spacing: 0) {
                        Picker("Tier", selection: $tier) {
                            ForEach(PlaceTier.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                        switch tier {
                        case .places: list
                        case .towns: townList
                        }
                    }
                }
            }
            .navigationTitle("Places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if viewModel.working {
                    ToolbarItem(placement: .topBarTrailing) { ProgressView() }
                }
            }
        }
        .task { await viewModel.refresh() }
        .onDisappear { viewModel.stopNaming() }
    }

    private var list: some View {
        List {
            Section {
                ForEach(viewModel.places) { place in
                    NavigationLink {
                        PlaceDetailView(place: place, container: container)
                    } label: {
                        PlaceRowView(place: place)
                    }
                }
            } header: {
                Text("\(viewModel.totals.visits) visits to \(viewModel.totals.places) places")
            } footer: {
                Text(
                    "A visit means you stopped: at least five minutes inside about a hundred "
                        + "metres. Driving through somewhere does not count, and leaving and "
                        + "coming back counts twice. Names are looked up from Apple Maps — open "
                        + "a place to correct one."
                )
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await viewModel.refresh() }
    }

    private var townList: some View {
        List {
            if viewModel.towns.isEmpty {
                Section {
                    Text(
                        "No town is known for anywhere you have stopped yet. Names and towns are "
                            + "looked up from Apple Maps a few at a time, so give it a moment — or "
                            + "a connection, if it has not had one."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(viewModel.towns) { town in
                        NavigationLink {
                            TownDetailView(town: town, container: container)
                        } label: {
                            TownRowView(town: town)
                        }
                    }
                } header: {
                    Text(
                        "\(viewModel.towns.reduce(0) { $0 + $1.trips }) visits to "
                            + "\(viewModel.towns.count) towns"
                    )
                } footer: {
                    Text(
                        "Counted from the places you stopped, not from the map — driving through "
                            + "somewhere is not going there. Running three errands around one town "
                            + "in an afternoon is one visit to the town and three to places in it; "
                            + "a gap of more than six hours starts a new one."
                    )
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await viewModel.refresh() }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Nowhere yet", systemImage: "mappin.slash")
        } description: {
            if settingsStore.settings.keepRawFixesDays == 0 {
                Text(
                    "Raw fixes are not being stored, and visits are found in them. Settings → "
                        + "Your data → Keep raw fixes for will turn that back on."
                )
            } else {
                Text(
                    "Stop somewhere for five minutes with tracking on and it will show up here."
                )
            }
        }
    }
}

private struct TownRowView: View {
    let town: Town

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(town.label).lineLimit(1)
            Text(
                "\(town.trips) \(town.trips == 1 ? "visit" : "visits")"
                    + " · \(town.stops) \(town.stops == 1 ? "stop" : "stops")"
                    + " · \(DayFormat.spell(town.seconds)) in all"
                    + " · last \(DayFormat.relative(town.lastSeen))"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}

/// The places inside one town, which is the question a town row raises.
@MainActor
private struct TownDetailView: View {

    let town: Town
    let container: AppContainer

    @State private var places: [PlaceRow] = []

    var body: some View {
        List {
            Section {
                LabeledContent("Visits") { Text("\(town.trips)").monospacedDigit() }
                LabeledContent("Stops made") { Text("\(town.stops)").monospacedDigit() }
                LabeledContent("Time there") {
                    Text(DayFormat.spell(town.seconds)).monospacedDigit()
                }
                LabeledContent("First") { Text(DayFormat.dateAndTime(town.firstSeen)) }
                LabeledContent("Most recent") { Text(DayFormat.dateAndTime(town.lastSeen)) }
            }
            if !places.isEmpty {
                Section("Where you stopped") {
                    ForEach(places) { place in
                        NavigationLink {
                            PlaceDetailView(place: place, container: container)
                        } label: {
                            PlaceRowView(place: place)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(town.label)
        .navigationBarTitleDisplayMode(.inline)
        .task { places = await container.exploration.places(in: town.key) }
    }
}

private struct PlaceRowView: View {
    let place: PlaceRow

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(place.name)
                    .lineLimit(1)
                if place.needsLookup {
                    Image(systemName: "ellipsis.circle")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("Still looking up a name")
                }
            }
            if let whereabouts = place.whereabouts {
                Text(whereabouts).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(
                "\(place.visits) \(place.visits == 1 ? "visit" : "visits")"
                    + " · \(DayFormat.spell(place.totalSeconds)) in all"
                    + " · last \(DayFormat.relative(place.lastSeen))"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(.vertical, 2)
    }
}
