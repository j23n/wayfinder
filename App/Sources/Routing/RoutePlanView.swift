import SwiftUI

/// The route preview panel: travel profile, summary, maneuver list, voice cue.
struct RoutePlanView: View {
    @Binding var profile: TravelProfile
    let route: RouteResult?
    let approximate: Bool     // true when no Valhalla tiles: straight-line preview
    let isRouting: Bool
    let error: String?
    let destinationLabel: String?
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Profile", selection: $profile) {
                    ForEach(TravelProfile.allCases, id: \.self) { p in
                        Text(p.label).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                Button("Clear", role: .destructive) { onClear() }
            }

            if isRouting {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Finding route…").font(.subheadline)
                }
            } else if let route {
                HStack(spacing: 12) {
                    Text(route.summary).font(.headline)
                    if approximate {
                        Text("straight-line preview")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.orange.opacity(0.2), in: Capsule())
                    }
                    Spacer()
                    if let first = route.steps.first {
                        Button {
                            VoiceGuide.shared.speak(first.instruction)
                        } label: {
                            Image(systemName: "speaker.wave.2")
                        }
                        .accessibilityLabel("Speak first instruction")
                    }
                }
                if !route.steps.isEmpty {
                    stepsList(route)
                }
            } else if let error {
                Text(error).font(.subheadline).foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private func stepsList(_ route: RouteResult) -> some View {
        let shown = route.steps.prefix(12)
        DisclosureGroup("Turn-by-turn (\(route.steps.count))") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: iconName(step.maneuver))
                            .frame(width: 20)
                            .foregroundStyle(.tint)
                        Text(step.instruction).font(.subheadline)
                        Spacer()
                        if step.distanceMeters > 0 {
                            Text(formatDistance(step.distanceMeters))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
            .padding(.top, 4)
        }
        .font(.subheadline)
    }

    private func formatDistance(_ meters: Double) -> String {
        meters >= 1000
            ? String(format: "%.1f km", meters / 1000)
            : String(format: "%.0f m", meters)
    }

    private func iconName(_ maneuver: RouteStep.Maneuver) -> String {
        switch maneuver {
        case .depart: "arrow.up.forward"
        case .turnLeft: "arrow.turn.up.left"
        case .turnRight: "arrow.turn.up.right"
        case .slightLeft: "arrow.up.left"
        case .slightRight: "arrow.up.right"
        case .uTurn: "arrow.uturn.left"
        case .straight: "arrow.up"
        case .arrive: "mappin.circle"
        }
    }
}
