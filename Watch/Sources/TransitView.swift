import SwiftUI

/// What to do now on a trip by public transport: where to walk, what to take, how many stops are left and where to get off.
struct TransitView: View {
    let going: WatchModel.Going
    @Environment(WatchModel.self) private var model
    /// The wrist is down, and the screen shows less to save power.
    @Environment(\.isLuminanceReduced) private var isDim

    var body: some View {
        let isLast = if case .getOff = going.guide.moment() { true } else { false }
        TimelineView(.periodic(from: .now, by: 10)) { context in
            VStack(alignment: .leading, spacing: 4) {
                if let moment = going.guide.moment(at: context.date) { show(moment, at: context.date) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(isDim ? Color.white.opacity(0.75) : .white)
        .padding(.horizontal, 8)
        .containerBackground(isLast && !isDim ? Theme.accent : .black, for: .tabView)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func show(_ moment: TransitMoment, at now: Date) -> some View {
        // With the times to expect, which aren't the planned ones after a missed train
        let coming = going.guide.coming(at: now), rides = coming.compactMap(\.ride)
        switch moment {
        case .walk(let to, let turn, let meters, let then):
            head(turn?.sign.symbol ?? "figure.walk", model.units.distance(meters))
            title(turn?.text ?? "Walk to " + to)
            Spacer(minLength: 0)
            if let then { next(rides.first ?? then) } else { end(at: now) }
        case .change(let ride, let seconds):
            head("figure.walk", Units.duration(seconds))
            title("Change to the " + ride.line.sign)
            Spacer(minLength: 0)
            next(rides.first ?? ride)
        case .wait(let ride):
            let leaves = ride.departures(from: now)
            HStack(spacing: 8) {
                LineBadge(line: ride.line, isLarge: true)
                big(time(until: ride, at: now))
            }
            if !ride.headsign.isEmpty { title("towards " + ride.headsign) }
            note("From " + (ride.stops.first?.name ?? ""))
            Spacer(minLength: 0)
            if leaves.count > 1 { note("Then " + leaves.dropFirst().prefix(2).map(clock).joined(separator: ", ")) }
            note("Ride \(stops(ride.count)), \(Units.duration(Units.seconds(from: ride.start, to: ride.end)))")
        case .ride(let ride, let left, let next):
            HStack(spacing: 8) {
                LineBadge(line: ride.line, isLarge: true)
                big(stops(left))
            }
            title("Get off at " + (ride.stops.last?.name ?? ""))
            Spacer(minLength: 0)
            let expected = rides.first ?? ride
            stop(next.name, ride.stops.firstIndex(of: next).map { expected.stops[$0].time } ?? next.time)
            if let last = expected.stops.last { stop(last.name, last.time, isBold: true) }
        case .getOff(let ride, let then):
            Image(systemName: "figure.walk.departure").font(.system(size: 30, weight: .bold)).accessibilityHidden(true)
            Text("Get off at the next stop").font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(ride.stops.last?.name ?? "").font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            switch then?.kind {
            case .change(let other): line("Then", other.line, clock((rides.dropFirst().first ?? other).start))
            case .walk: Text("Then walk " + Units.duration(then?.seconds ?? 0)).font(.footnote)
            case .ride, .stop, nil: EmptyView()
            }
        }
    }

    // MARK: Parts of the screen

    private func head(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: isDim ? .regular : .bold)).frame(minWidth: 40)
            big(text)
        }
    }

    private func big(_ text: String) -> some View {
        Text(text).font(.system(size: 32, weight: isDim ? .regular : .bold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
    }

    private func title(_ text: String) -> some View { Text(text).font(.headline).lineLimit(3).minimumScaleFactor(0.8) }

    private func note(_ text: String) -> some View { Text(text).font(.footnote).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8) }

    private func line(_ text: String, _ line: Journey.Line, _ time: String) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.footnote)
            LineBadge(line: line)
            Spacer(minLength: 0)
            Text(time).font(.callout.weight(.semibold)).monospacedDigit()
        }
    }

    /// The ride after a walk, and when it leaves.
    private func next(_ ride: Ride) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                LineBadge(line: ride.line)
                Spacer(minLength: 0)
                Text("Leaves " + clock(ride.start)).font(.callout.weight(.semibold)).monospacedDigit()
            }
            if !ride.headsign.isEmpty { note("towards " + ride.headsign) }
        }
    }

    private func stop(_ name: String, _ time: Date, isBold: Bool = false) -> some View {
        HStack {
            Text(name).lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Text(clock(time)).monospacedDigit()
        }
        .font(.callout.weight(isBold ? .semibold : .regular))
        .foregroundStyle(isBold ? Color.white : Theme.muted)
    }

    /// The last walk: how far the trip is, and when the person is there.
    private func end(at now: Date) -> some View {
        let guide = going.guide, arrive = now.addingTimeInterval(guide.progress.secondsLeft)
        return VStack(spacing: 4) {
            Bar(part: guide.trip.meters > 0 ? guide.progress.at / guide.trip.meters : 0, color: isDim ? Theme.muted : Theme.pink)
            HStack {
                Text(Units.duration(guide.progress.secondsLeft))
                Spacer()
                Text(clock(arrive)).foregroundStyle(Theme.muted)
            }
            .font(.callout.weight(.semibold))
            .monospacedDigit()
        }
    }

    // MARK: Words

    private func clock(_ time: Date) -> String { Units.clock(time, in: going.zone) }

    private func stops(_ count: Int) -> String { count == 1 ? "1 stop" : "\(count) stops" }

    private func time(until ride: Ride, at now: Date) -> String {
        // One that is late may still come, and nobody knows when
        guard let next = ride.departures(from: now).first else { return "Due " + clock(ride.start) }
        let seconds = next.timeIntervalSince(now)
        return seconds < 30 ? "Now" : seconds < 5400 ? Units.duration(seconds) : clock(next)
    }
}

/// What is still to come: the stops of this ride, and then each walk and ride.
struct TransitSteps: View {
    let going: WatchModel.Going

    var body: some View {
        let guide = going.guide, parts = guide.coming(), now = parts.first
        if let now, let ride = now.ride {
            ForEach(Array(zip(ride.stops, ride.meters).enumerated()).filter { $0.element.1 > guide.progress.at - now.at + 20 }, id: \.offset) { stop in
                row(clock(stop.element.0.time), "") { Text(stop.element.0.name).font(.body.weight(stop.offset == ride.count ? .semibold : .regular)).lineLimit(2) }
            }
        }
        ForEach(parts.dropFirst()) { part in
            switch part.kind {
            case .walk(let to, _): row(clock(part.start), Units.duration(part.seconds)) { Text("Walk to " + to).font(.body.weight(.semibold)).lineLimit(2) }
            case .change(let ride): row(clock(part.start), Units.duration(part.seconds)) { Text("Change to the " + ride.line.sign).font(.body.weight(.semibold)).lineLimit(2) }
            case .ride(let ride):
                row(clock(part.start), "Get off at \(ride.stops.last?.name ?? ""), \(clock(ride.end))") {
                    HStack(spacing: 6) {
                        LineBadge(line: ride.line)
                        Text(ride.headsign).font(.body.weight(.semibold)).lineLimit(1)
                    }
                }
            case .stop(_, let name): row(clock(part.start), "") { Text(name).font(.body.weight(.semibold)).lineLimit(2) }
            }
        }
        if let arrive = parts.last?.end ?? guide.trip.arrive { row(clock(arrive), "") { Text("Arrive at " + going.spot.name).font(.body.weight(.semibold)).lineLimit(2) } }
    }

    private func clock(_ time: Date) -> String { Units.clock(time, in: going.zone) }

    private func row(_ time: String, _ note: String, @ViewBuilder _ title: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(time).font(.footnote).monospacedDigit().foregroundStyle(Theme.muted).frame(width: 38, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                title()
                if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(Theme.muted).lineLimit(2) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A bus or train line's number in its color.
struct LineBadge: View {
    let line: Journey.Line
    var isLarge = false

    var body: some View {
        let hex = LineColor.hex(line)
        Text(line.sign)
            .font(isLarge ? .title3.bold() : .footnote.bold())
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(LineColor.isLight(hex) ? .black : .white)
            .padding(.horizontal, isLarge ? 8 : 6)
            .frame(minWidth: isLarge ? 36 : 28, minHeight: isLarge ? 32 : 22)
            .background(Color(hex: hex), in: .rect(cornerRadius: isLarge ? 8 : 6))
    }
}
