import SwiftUI
import RoamedCore

/**
 The panel that winds the map back through its own history.

 Deliberately a transport deck rather than a bare slider. A slider across a decade is three pixels
 to the week, which is fine for finding roughly when and useless for watching a fortnight fill in -
 so the arrows step by a chosen unit and playback walks it at a chosen speed, and the slider is
 there for getting roughly somewhere before either.
 */
@MainActor
struct TimeMachineBar: View {

    @ObservedObject var viewModel: TimeMachineViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            header
            if viewModel.loading {
                ProgressView().frame(maxWidth: .infinity).padding(.vertical, 18)
            } else if viewModel.hasRange {
                slider
                transport
                units
                footnote
            } else {
                Text(
                    "There is only one day on record so far, so there is nothing yet to wind back "
                        + "through. Come back after a week or two of tracking."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 12)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.loading ? "Reading your history" : TimeMachineBar.longDate(viewModel.shownTime))
                    .font(.headline)
                    .monospacedDigit()
                if !viewModel.loading {
                    Text(
                        "\(viewModel.shownCount) squares · "
                            + ExplorationStats.formatArea(viewModel.shownAreaSquareMeters)
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }
            Spacer()
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("Close the time machine")
        }
    }

    private var slider: some View {
        VStack(spacing: 2) {
            Slider(
                value: $viewModel.fraction,
                in: 0...1,
                onEditingChanged: { editing in if editing { viewModel.stop() } }
            )
            .tint(RoamedTheme.accent)
            HStack {
                Text(TimeMachineBar.shortDate(viewModel.start))
                Spacer()
                Text(TimeMachineBar.shortDate(viewModel.end))
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .monospacedDigit()
        }
    }

    private var transport: some View {
        HStack(spacing: 10) {
            TransportButton(systemImage: "backward.end.fill", label: "Back to the beginning") {
                viewModel.rewindToStart()
            }
            TransportButton(
                systemImage: "backward.fill", label: "Rewind", on: viewModel.playing == .backwards
            ) { viewModel.play(.backwards) }

            TransportButton(
                systemImage: "minus", label: "One \(viewModel.step.rawValue.lowercased()) back"
            ) { viewModel.nudge(.backwards) }
            TransportButton(
                systemImage: "plus", label: "One \(viewModel.step.rawValue.lowercased()) on"
            ) { viewModel.nudge(.forwards) }

            TransportButton(
                systemImage: "forward.fill",
                label: "Fast forward",
                on: viewModel.playing == .forwards
            ) { viewModel.play(.forwards) }
            TransportButton(systemImage: "forward.end.fill", label: "Jump to today") {
                viewModel.jumpToToday()
            }
        }
    }

    /// The size of a step, and how fast playback takes them.
    private var units: some View {
        HStack(spacing: 12) {
            Picker("Step", selection: $viewModel.step) {
                ForEach(TimeStep.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            Menu {
                Picker("Speed", selection: $viewModel.speed) {
                    ForEach(PlaybackSpeed.allCases) { Text($0.label).tag($0) }
                }
            } label: {
                HStack(spacing: 2) {
                    Text(viewModel.speed.label).monospacedDigit()
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
                .font(.subheadline)
                .foregroundStyle(.primary)
            }
            .fixedSize()
            .accessibilityLabel("Playback speed, \(viewModel.speed.label)")
        }
    }

    @ViewBuilder
    private var footnote: some View {
        let undated = viewModel.undatedCount
        Text(
            "The map is frozen at the moment you opened this, so anything recorded while you scrub "
                + "shows up when you close it."
                + (undated > 0
                    ? " \(undated) squares came from a file with no dates in it, and are shown "
                        + "throughout — there is no moment to make them appear at."
                    : "")
        )
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let long: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }()

    private static let short: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMyyyy")
        return formatter
    }()

    static func longDate(_ epochMillis: Int64) -> String {
        long.string(from: Date(timeIntervalSince1970: Double(epochMillis) / 1000.0))
    }

    static func shortDate(_ epochMillis: Int64) -> String {
        short.string(from: Date(timeIntervalSince1970: Double(epochMillis) / 1000.0))
    }
}

private struct TransportButton: View {
    let systemImage: String
    let label: String
    var on = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(
                    Circle().fill(on ? RoamedTheme.accent.opacity(0.25) : Color.clear)
                )
                .foregroundStyle(on ? RoamedTheme.accent : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
