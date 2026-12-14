import SwiftUI
import RoamedCore

@MainActor
final class PlaceDetailViewModel: ObservableObject {

    @Published private(set) var place: PlaceRow
    @Published private(set) var visits: [VisitRow] = []
    @Published private(set) var loading = true
    @Published var renaming = false
    @Published var draftName = ""

    private let exploration: ExplorationRepository

    init(place: PlaceRow, exploration: ExplorationRepository) {
        self.place = place
        self.exploration = exploration
    }

    func load() async {
        visits = await exploration.visits(placeId: place.id)
        if let fresh = await exploration.place(id: place.id) { place = fresh }
        loading = false
    }

    func beginRename() {
        draftName = place.name
        renaming = true
    }

    func commitRename() async {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != place.name else { return }
        await exploration.rename(placeId: place.id, to: name)
        if let fresh = await exploration.place(id: place.id) { place = fresh }
    }
}

/// One place: what it is called, how often you have been, and every time you went.
@MainActor
struct PlaceDetailView: View {

    @StateObject private var viewModel: PlaceDetailViewModel

    init(place: PlaceRow, container: AppContainer) {
        _viewModel = StateObject(
            wrappedValue: PlaceDetailViewModel(place: place, exploration: container.exploration)
        )
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(viewModel.place.name)
                        .font(.title3.weight(.semibold))
                    if let whereabouts = viewModel.place.whereabouts {
                        Text(whereabouts).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(PlaceLookup.format(
                        latitude: viewModel.place.latitude, longitude: viewModel.place.longitude
                    ))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                }
                .padding(.vertical, 4)

                LabeledContent("Visits") {
                    Text("\(viewModel.place.visits)").monospacedDigit()
                }
                LabeledContent("Time there") {
                    Text(DayFormat.spell(viewModel.place.totalSeconds)).monospacedDigit()
                }
                LabeledContent("First") {
                    Text(DayFormat.dateAndTime(viewModel.place.firstSeen)).monospacedDigit()
                }
                LabeledContent("Most recent") {
                    Text(DayFormat.dateAndTime(viewModel.place.lastSeen)).monospacedDigit()
                }
            } footer: {
                if viewModel.place.isUserNamed {
                    Text("You named this one, so a lookup will not overwrite it.")
                } else if viewModel.place.needsLookup {
                    Text("Still looking up a name for this one.")
                } else {
                    Text(
                        "Named from Apple Maps, which gets the business on the corner right more "
                            + "often than the block of flats. Rename it and the name sticks."
                    )
                }
            }

            Section("Every visit") {
                if viewModel.loading {
                    ProgressView()
                } else {
                    ForEach(viewModel.visits) { visit in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(DayFormat.dateAndTime(visit.arrival))
                                .font(.subheadline)
                                .monospacedDigit()
                            Text(
                                "stayed \(DayFormat.spell(visit.seconds))"
                                    + " · left \(DayFormat.clock(visit.departure))"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(viewModel.place.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Rename") { viewModel.beginRename() }
            }
        }
        .alert("Rename this place", isPresented: $viewModel.renaming) {
            TextField("Name", text: $viewModel.draftName)
            Button("Save") { Task { await viewModel.commitRename() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What you call it. Apple Maps will not overwrite this.")
        }
        .task { await viewModel.load() }
    }
}
