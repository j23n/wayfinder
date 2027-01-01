import SwiftUI

/// What comes next on the way. Turning the crown shows the steps.
struct GuidanceView: View {
    let going: WatchModel.Going
    @Environment(WatchModel.self) private var model
    @State private var page = Page.first

    enum Page {
        case next, map, steps

        /// For pictures, the tour can start with the map.
        static var first: Page {
            #if DEBUG
            if ProcessInfo.processInfo.environment["WAYFINDER_PAGE"] == "map" { return .map }
            #endif
            return .next
        }
    }

    /// The screen has the accent behind it then, and pink can't be read on that.
    private var isGettingOff: Bool { page == .next && getsOff }
    private var getsOff: Bool { if !going.guide.progress.isOff, case .getOff = going.guide.moment() { true } else { false } }

    var body: some View {
        if let turn = model.turn { TurnView(step: turn) } else {
            NavigationStack {
                TabView(selection: $page) {
                    Group {
                        if going.guide.progress.isOff { OffView(going: going) } else if going.guide.progress.stop != nil { StopView(going: going) }
                        else if going.guide.trip.mode == .transit { TransitView(going: going) } else { NextView(guide: going.guide, zone: going.zone) }
                    }
                    .tag(Page.next)
                    MapPage(going: going).tag(Page.map)
                    StepsView(going: going).tag(Page.steps)
                }
                .tabViewStyle(.verticalPage)
                // On the map, the streets need the room
                .navigationTitle { Text(page == .map ? "" : going.spot.name).foregroundStyle(isGettingOff ? .white : Theme.pink) }
            }
        }
    }
}

/// The next turn, how far it is, and when the person arrives.
private struct NextView: View {
    let guide: Guide
    /// For the time of arrival.
    let zone: TimeZone
    @Environment(WatchModel.self) private var model
    /// The wrist is down, and the screen shows less to save power.
    @Environment(\.isLuminanceReduced) private var isDim

    var body: some View {
        let p = guide.progress, next = guide.next
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: next?.sign.symbol ?? "arrow.up").font(.system(size: 34, weight: isDim ? .regular : .bold)).frame(minWidth: 40)
                Text(model.units.distance(p.toNext)).font(.system(size: 32, weight: isDim ? .regular : .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            }
            Text(next?.text ?? "").font(.headline).lineLimit(3).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            Bar(part: guide.trip.meters > 0 ? p.at / guide.trip.meters : 0, color: isDim ? Theme.muted : Theme.pink)
            HStack {
                Text(Units.duration(p.secondsLeft))
                Spacer()
                Text(Units.clock(Date().addingTimeInterval(p.secondsLeft), in: zone)).foregroundStyle(Theme.muted)
            }
            .font(.callout.weight(.semibold))
            .monospacedDigit()
        }
        .foregroundStyle(isDim ? Color.white.opacity(0.75) : .white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
    }
}

struct Bar: View {
    let part: Double
    let color: Color

    var body: some View {
        GeometryReader { space in
            Capsule().fill(Color(hex: "333B42"))
            Capsule().fill(color).frame(width: max(4, space.size.width * min(1, max(0, part))))
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// Fills the screen for a moment, right at the turn.
private struct TurnView: View {
    let step: Step
    @Environment(WatchModel.self) private var model

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: step.sign.symbol).font(.system(size: 68, weight: .bold))
            Text(step.sign.label).font(.title3.bold()).multilineTextAlignment(.center)
            if !step.street.isEmpty { Text(step.street).font(.headline).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8) }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.accent)
        .ignoresSafeArea()
        .onTapGesture { model.hideTurn() }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// Off the route: which way it is, and whether a new one comes.
private struct OffView: View {
    let going: WatchModel.Going
    @Environment(WatchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let back = model.back, let here = model.position.coordinate {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.up").font(.system(size: 34, weight: .bold)).rotationEffect(.degrees(turn(from: model.position.direction, to: here.bearing(to: back)))).frame(width: 40, height: 40)
                    Text(model.units.distance(here.distance(to: back))).font(.system(size: 32, weight: .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Text("Off the route").font(.headline)
            Text(text).font(.footnote).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        if going.guide.trip.isTrail { return "Go back to the trail." }
        if going.guide.trip.mode == .transit { return "Go back to it, or end the trip and choose another." }
        if going.led != nil, model.isPhoneNear { return "Your iPhone looks for a new route." }
        return model.isAskingAgain ? "Looking for a new route…" : "Turn back. A new route needs your iPhone."
    }
}

/// At a stop that the person chose on the iPhone.
private struct StopView: View {
    let going: WatchModel.Going
    @Environment(WatchModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "mappin").font(.system(size: 30, weight: .bold)).accessibilityHidden(true)
            Text(going.guide.next?.text ?? "").font(.headline).lineLimit(3).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            // From here, the iPhone looks for the next bus or train
            if going.guide.trip.mode == .transit { Text("Go on from your iPhone").font(.footnote).foregroundStyle(Theme.muted) } else { Button("Go on") { model.skip() }.buttonStyle(MainButton()) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
    }
}

private struct StepsView: View {
    let going: WatchModel.Going
    @Environment(WatchModel.self) private var model

    private var guide: Guide { going.guide }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Button("End") { model.end() }.buttonStyle(MainButton(fill: Theme.red))
                    Button("Skip") { model.skip() }.buttonStyle(MainButton(fill: Theme.button)).accessibilityLabel("Skip to the next step")
                }
                if guide.trip.mode == .transit { TransitSteps(going: going) } else { turns }
            }
            .padding(.horizontal, 8)
        }
    }

    private var turns: some View {
        ForEach(guide.trip.steps.dropFirst(guide.progress.step + 1)) { step in
            HStack(spacing: 10) {
                Image(systemName: step.sign.symbol).font(.system(size: 16, weight: .semibold)).frame(width: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(step.street.isEmpty ? step.text : step.street).font(.body.weight(.semibold)).lineLimit(2)
                    Text("In " + model.units.distance(step.at - guide.progress.at)).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(step.text + ", in " + model.units.spoken(step.at - guide.progress.at))
        }
    }
}

struct ArrivedView: View {
    let name: String
    @Environment(WatchModel.self) private var model

    var body: some View {
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            Image(systemName: "flag.fill").font(.system(size: 30)).accessibilityHidden(true)
            Text("You have arrived").font(.headline)
            Text(name).font(.body).foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.center)
            Spacer(minLength: 0)
            Button("Done") { model.end() }.buttonStyle(MainButton(fill: Theme.button))
        }
        .padding(.horizontal, 8)
    }
}
