import SwiftUI
import CoreLocation
import RoamedCore

/// A journey that has been worked out and is waiting to be confirmed before anything is uncovered.
struct PendingConnection: Identifiable {
    let id = UUID()
    let from: ResolvedPlace
    let to: ResolvedPlace
    let mode: GapFillKind
    /// The road route, point by point. Empty for a straight line, which needs no route.
    let route: [TrackPointRecord]
    let distanceMeters: Double

    var summary: String {
        let how = mode == .roads
            ? "\(ExplorationStats.formatDistance(distanceMeters)) by road, counted as travelled."
            : "\(ExplorationStats.formatDistance(distanceMeters)) in a straight line, counted as "
                + "flown over and tinted blue."
        return "From  \(from.label)\nTo  \(to.label)\n\n\(how)"
    }
}

@MainActor
final class ConnectPlacesViewModel: ObservableObject {

    @Published var from = ""
    @Published var to = ""
    @Published var mode: GapFillKind = .roads
    @Published private(set) var busy: String?
    @Published var message: String?
    @Published var pending: PendingConnection?

    private let exploration: ExplorationRepository
    private let settingsStore: SettingsStore

    init(exploration: ExplorationRepository, settingsStore: SettingsStore) {
        self.exploration = exploration
        self.settingsStore = settingsStore
    }

    var canLookUp: Bool {
        busy == nil
            && !from.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !to.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /**
     Works the journey out without changing anything yet.

     Everything is resolved before you are asked: both ends, and for a road journey the route
     itself, so the distance in the confirmation is the real one and a pair with no road between
     them fails here rather than after you have agreed to it. A typo in an address geocodes to
     somewhere perfectly real, so seeing what was actually found is the only guard there is.
     */
    func lookUp() async {
        guard busy == nil else { return }
        busy = "Looking those up…"
        defer { busy = nil }
        do {
            let start = try await PlaceLookup.resolve(from)
            let end = try await PlaceLookup.resolve(to)
            switch mode {
            case .straight:
                pending = PendingConnection(
                    from: start, to: end, mode: mode, route: [],
                    distanceMeters: Geo.distanceMeters(
                        start.latitude, start.longitude, end.latitude, end.longitude
                    )
                )
            case .roads:
                busy = "Finding a route…"
                let coordinates = try await PlaceLookup.drivingRoute(
                    from: start.coordinate, to: end.coordinate
                )
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                let route = PlaceLookup.stamp(coordinates, from: now, to: now)
                pending = PendingConnection(
                    from: start, to: end, mode: mode, route: route,
                    distanceMeters: ConnectPlacesViewModel.length(of: coordinates)
                )
            }
        } catch {
            message = describeError(error)
        }
    }

    /// Uncovers the journey. Only ever reached from the confirmation.
    func apply(_ connection: PendingConnection) async {
        guard busy == nil else { return }
        pending = nil
        busy = "Uncovering…"
        defer { busy = nil }

        // Dated now, because that is the only honest answer: nobody knows when you went, and the
        // year a square was first seen is what the per-year figures are built from.
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        do {
            let added = try await exploration.fillGap(
                from: connection.from.point(at: now),
                to: connection.to.point(at: now),
                with: connection.mode == .roads ? .roads(connection.route) : .straightLine,
                settings: settingsStore.settings
            )
            message = added == 0
                ? "That ground was already uncovered."
                : "Uncovered \(added) new squares between \(connection.from.label) and "
                    + "\(connection.to.label)."
            from = ""
            to = ""
        } catch {
            message = describeError(error)
        }
    }

    private static func length(of coordinates: [CLLocationCoordinate2D]) -> Double {
        guard coordinates.count > 1 else { return 0 }
        var total = 0.0
        for index in 1..<coordinates.count {
            total += Geo.distanceMeters(
                coordinates[index - 1].latitude, coordinates[index - 1].longitude,
                coordinates[index].latitude, coordinates[index].longitude
            )
        }
        return total
    }
}

@MainActor
struct ConnectPlacesView: View {

    @StateObject private var viewModel: ConnectPlacesViewModel

    init(container: AppContainer) {
        _viewModel = StateObject(
            wrappedValue: ConnectPlacesViewModel(
                exploration: container.exploration,
                settingsStore: container.settings
            )
        )
    }

    var body: some View {
        Form {
            Section {
                TextField("From", text: $viewModel.from, axis: .vertical)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                TextField("To", text: $viewModel.to, axis: .vertical)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
            } header: {
                Text("The two ends")
            } footer: {
                Text(
                    "An address, a place name, or a latitude and longitude — "
                        + "“39.9626, -76.7277”, “39.9626 N, 76.7277 W” and “geo:39.9626,-76.7277” "
                        + "all work. Anything that is not a coordinate pair is looked up, which "
                        + "needs a connection."
                )
            }

            Section {
                Picker("Connect by", selection: $viewModel.mode) {
                    Text("Road").tag(GapFillKind.roads)
                    Text("Straight line").tag(GapFillKind.straight)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(
                    viewModel.mode == .roads
                        ? "Asks Apple Maps for the driving route and uncovers the ground along it, "
                            + "counted as travelled. It needs a connection, and there has to be a "
                            + "road: it will not cross an ocean."
                        : "Uncovers the great circle between the two, which is the path a flight "
                            + "really takes. Recorded as flown over and tinted blue on the map, "
                            + "the same as a flight the app spotted for itself."
                )
            }

            Section {
                Button {
                    Task { await viewModel.lookUp() }
                } label: {
                    if viewModel.busy != nil {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(viewModel.busy ?? "")
                        }
                    } else {
                        Text("Look up and preview")
                    }
                }
                .disabled(!viewModel.canLookUp)
            } footer: {
                Text(
                    "You will be shown what was found, and how far it is, before anything is "
                        + "uncovered. This is the one place the map takes your word for a journey "
                        + "instead of having watched it, so nothing happens by accident."
                )
            }
        }
        .navigationTitle("Connect two places")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Uncover this journey?",
            isPresented: Binding(
                get: { viewModel.pending != nil },
                set: { if !$0 { viewModel.pending = nil } }
            ),
            titleVisibility: .visible,
            presenting: viewModel.pending
        ) { connection in
            Button("Uncover") { Task { await viewModel.apply(connection) } }
            Button("Cancel", role: .cancel) { viewModel.pending = nil }
        } message: { connection in
            Text(connection.summary)
        }
        .alert(
            "Roamed",
            isPresented: Binding(
                get: { viewModel.message != nil },
                set: { if !$0 { viewModel.message = nil } }
            ),
            actions: { Button("OK", role: .cancel) { viewModel.message = nil } },
            message: { Text(viewModel.message ?? "") }
        )
    }
}
