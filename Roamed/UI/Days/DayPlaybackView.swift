import SwiftUI
import MapKit
import UIKit
import RoamedCore

@MainActor
struct DayPlaybackView: View {

    @Environment(\.colorScheme) private var colorScheme
    @StateObject private var viewModel: DayPlaybackViewModel

    init(recordedDay: RecordedDay, container: AppContainer) {
        _viewModel = StateObject(
            wrappedValue: DayPlaybackViewModel(
                recordedDay: recordedDay,
                exploration: container.exploration,
                settingsStore: container.settings
            )
        )
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                DayMapView(day: viewModel.day, cursor: viewModel.cursor)
                    .frame(height: max(240, geometry.size.height * 0.46))
                    .overlay(alignment: .topTrailing) { clock.padding(12) }

                ScrollView {
                    VStack(spacing: 20) {
                        transport
                        if !viewModel.day.fillableGaps.isEmpty { gaps }
                        save
                    }
                    .padding(16)
                }
            }
        }
        .navigationTitle(DayFormat.heading(viewModel.recordedDay.date))
        .navigationBarTitleDisplayMode(.inline)
        .overlay { if let busy = viewModel.busy { working(busy) } }
        .alert(
            "Roamed",
            isPresented: Binding(
                get: { viewModel.message != nil },
                set: { if !$0 { viewModel.message = nil } }
            ),
            actions: { Button("OK", role: .cancel) { viewModel.message = nil } },
            message: { Text(viewModel.message ?? "") }
        )
        .task { await viewModel.load() }
        .onDisappear { viewModel.pause() }
    }

    // MARK: - Pieces

    private var clock: some View {
        Text(viewModel.cursor.map { DayFormat.clock($0.timestamp) } ?? "—")
            .font(.title3.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
    }

    private var transport: some View {
        VStack(spacing: 12) {
            Slider(
                value: Binding(
                    get: { viewModel.progress },
                    set: { viewModel.scrub(toFraction: $0) }
                ),
                in: 0...1,
                onEditingChanged: { editing in if editing { viewModel.pause() } }
            )
            .disabled(viewModel.day.isEmpty)

            HStack(spacing: 20) {
                Button {
                    viewModel.togglePlay()
                } label: {
                    Image(systemName: playIcon)
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 58, height: 58)
                        .background(RoamedTheme.accent, in: Circle())
                }
                .disabled(viewModel.day.isEmpty)
                .accessibilityLabel(viewModel.isPlaying ? "Pause" : "Play")

                VStack(alignment: .leading, spacing: 6) {
                    Picker("Speed", selection: $viewModel.speed) {
                        ForEach(PlaybackSpeed.allCases) { speed in
                            Text(speed.label).tag(speed)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var playIcon: String {
        if viewModel.isPlaying { return "pause.fill" }
        return viewModel.isFinished ? "arrow.counterclockwise" : "play.fill"
    }

    private var summary: String {
        guard !viewModel.day.isEmpty else { return "Nothing was recorded that day." }
        let distance = ExplorationStats.formatDistance(viewModel.day.distanceMeters)
        let moving = DayFormat.duration(viewModel.day.playbackSeconds)
        return "\(distance) over \(moving) of movement · about \(viewModel.timesRealSpeed)× real time"
    }

    private var gaps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Gaps")
                .font(.headline)
            Text(
                "The tracker has a fix either side of these and no idea what happened between. "
                    + "Nothing is filled in unless you say so."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            ForEach(viewModel.day.fillableGaps) { gap in
                GapCard(
                    gap: gap,
                    isFilled: viewModel.filled.contains(gap.id),
                    onFill: { kind in Task { await viewModel.fill(gap, with: kind) } }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var save: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                Task { await viewModel.saveToPhotos(dark: colorScheme == .dark) }
            } label: {
                Label("Save this day to Photos", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(viewModel.day.isEmpty || viewModel.busy != nil)

            Text(
                "Renders the replay as a video at the speed set above and adds it to your photo "
                    + "library. Nothing is uploaded; the video is made on the phone."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func working(_ label: String) -> some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                Text(label).font(.subheadline)
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// One hole in the day, and the two honest ways of crossing it.
private struct GapCard: View {

    let gap: TrackGap
    let isFilled: Bool
    let onFill: (GapFillKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(DayFormat.clock(gap.from.timestamp)) → \(DayFormat.clock(gap.to.timestamp))")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                Spacer()
                if isFilled {
                    Label("Filled", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(RoamedTheme.accent)
                }
            }
            Text(
                "\(ExplorationStats.formatDistance(gap.distanceMeters)) apart, "
                    + "\(DayFormat.duration(gap.seconds)) unrecorded"
                    + (gap.looksFlown ? " · fast enough to have been a flight" : "")
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            if !isFilled {
                HStack(spacing: 10) {
                    Button("Straight line") { onFill(.straight) }
                        .buttonStyle(.bordered)
                    Button("By road") { onFill(.roads) }
                        .buttonStyle(.bordered)
                }
                Text(
                    gap.looksFlown
                        ? "A straight line follows the great circle, the way a flight really goes, "
                            + "and is tinted blue on the map as flown-over ground."
                        : "A straight line is tinted blue as flown-over ground. By road asks Apple "
                            + "Maps for the driving route and counts it as travelled."
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - The map

/// The whole day's route, faint, with the part already replayed drawn over it.
private final class RoutePolyline: MKPolyline {}
/// A hole in the record, dashed, so the replay never quietly implies a route.
private final class GapPolyline: MKPolyline {}
private final class ProgressPolyline: MKPolyline {}

private final class HeadAnnotation: NSObject, MKAnnotation {
    @objc dynamic var coordinate = CLLocationCoordinate2D()
}

private struct DayMapView: UIViewRepresentable {

    let day: DayPath
    let cursor: PathCursor?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.isRotateEnabled = false
        mapView.pointOfInterestFilter = .excludingAll
        mapView.showsUserLocation = false
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.show(day: day, on: mapView)
        context.coordinator.move(to: cursor, day: day, on: mapView)
    }

    static func dismantleUIView(_ mapView: MKMapView, coordinator: Coordinator) {
        mapView.delegate = nil
    }

    final class Coordinator: NSObject, MKMapViewDelegate {

        /// Which day is currently drawn, so the static overlays are built once and not per frame.
        private var drawnDay: Int64 = -1
        /// One line per leg, because a replay must never join two separate journeys together.
        private var progress: [ProgressPolyline] = []
        private let head = HeadAnnotation()
        private var headShown = false
        /// The fix the progress line currently ends on; the line is rebuilt only when it moves.
        private var drawnCursor: (leg: Int, point: Int) = (-1, -1)

        func show(day: DayPath, on mapView: MKMapView) {
            guard day.start != drawnDay else { return }
            drawnDay = day.start
            drawnCursor = (-1, -1)
            progress = []
            headShown = false
            mapView.removeOverlays(mapView.overlays)
            mapView.removeAnnotations(mapView.annotations)
            guard !day.isEmpty else { return }

            for leg in day.legs where leg.points.count > 1 {
                var coordinates = leg.points.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
                mapView.addOverlay(
                    RoutePolyline(coordinates: &coordinates, count: coordinates.count),
                    level: .aboveLabels
                )
            }
            for gap in day.gaps where !gap.isStationary {
                var coordinates = [
                    CLLocationCoordinate2D(latitude: gap.from.latitude, longitude: gap.from.longitude),
                    CLLocationCoordinate2D(latitude: gap.to.latitude, longitude: gap.to.longitude),
                ]
                mapView.addOverlay(
                    GapPolyline(coordinates: &coordinates, count: coordinates.count),
                    level: .aboveLabels
                )
            }
            if let bounds = day.bounds() {
                mapView.setVisibleMapRect(
                    PathMovieRenderer.framedRect(for: bounds),
                    edgePadding: UIEdgeInsets(top: 40, left: 32, bottom: 40, right: 32),
                    animated: false
                )
            }
        }

        func move(to cursor: PathCursor?, day: DayPath, on mapView: MKMapView) {
            guard let cursor else { return }
            head.coordinate = CLLocationCoordinate2D(
                latitude: cursor.latitude, longitude: cursor.longitude
            )
            if !headShown {
                mapView.addAnnotation(head)
                headShown = true
            }
            guard (cursor.legIndex, cursor.pointIndex) != drawnCursor else { return }
            drawnCursor = (cursor.legIndex, cursor.pointIndex)

            mapView.removeOverlays(progress)
            progress = []
            for index in 0...cursor.legIndex where index < day.legs.count {
                let leg = day.legs[index]
                let points = index == cursor.legIndex
                    ? Array(leg.points.prefix(cursor.pointIndex + 1))
                    : leg.points
                guard points.count > 1 else { continue }
                var coordinates = points.map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
                let line = ProgressPolyline(coordinates: &coordinates, count: coordinates.count)
                progress.append(line)
                mapView.addOverlay(line, level: .aboveLabels)
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let line = overlay as? MKPolyline else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKPolylineRenderer(polyline: line)
            renderer.lineCap = .round
            renderer.lineJoin = .round
            switch overlay {
            case is GapPolyline:
                renderer.strokeColor = UIColor.systemRed.withAlphaComponent(0.6)
                renderer.lineWidth = 3
                renderer.lineDashPattern = [6, 6]
            case is ProgressPolyline:
                renderer.strokeColor = UIColor(RoamedTheme.trail)
                renderer.lineWidth = 6
            default:
                renderer.strokeColor = UIColor(RoamedTheme.trail).withAlphaComponent(0.28)
                renderer.lineWidth = 5
            }
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation is HeadAnnotation else { return nil }
            let identifier = "playhead"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: identifier)
            view.annotation = annotation
            view.image = Coordinator.headImage
            view.canShowCallout = false
            return view
        }

        /// A blue dot with a white ring, drawn once rather than per frame.
        private static let headImage: UIImage = {
            let size = CGSize(width: 22, height: 22)
            return UIGraphicsImageRenderer(size: size).image { context in
                let cgContext = context.cgContext
                cgContext.setFillColor(UIColor.systemBlue.cgColor)
                cgContext.fillEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3))
                cgContext.setStrokeColor(UIColor.white.cgColor)
                cgContext.setLineWidth(3)
                cgContext.strokeEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3))
            }
        }()
    }
}
