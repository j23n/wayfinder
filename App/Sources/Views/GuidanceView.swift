import SwiftUI
import WayfinderKit

/// The panel on the way: how long it still takes, and when pulled up, the steps and the options.
struct GuidanceView: View {
    @Environment(AppModel.self) private var model
    /// Whether the panel only has room for the time and the options.
    @State private var isLow = true

    var body: some View {
        if let guide = model.guide {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if guide.progress.hasArrived { arrived } else if let stop = guide.progress.stop { atStop(stop, guide) } else {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Units.duration(left(guide))).font(.title2.bold())
                                Text("\(model.settings.units.distance(guide.progress.left)) left, arrive \(Units.time(arrival(guide), in: model.zone))").font(.subheadline).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            Spacer(minLength: 0)
                            if !guide.trip.isTrail {
                                Button { model.skipStep() } label: { Image(systemName: "forward.end").font(.system(size: 15, weight: .semibold)) }
                                    .buttonStyle(BoxButton(isWide: false))
                                    .accessibilityLabel("Skip to the next step")
                            }
                            Button("End") { model.endGuiding() }.buttonStyle(BoxButton(fill: Theme.red, ink: .white, isWide: false))
                        }
                        if !guide.trip.ways.isEmpty { WayBar(trip: guide.trip, at: guide.progress.at) } else { bar(guide) }
                        if guide.trip.isTrail { along(guide).opacity(isLow ? 0 : 1).accessibilityHidden(isLow) } else {
                            if guide.trip.mode != .transit { OptionsRow() }
                            StepList(trip: guide.trip, current: guide.progress.step).opacity(isLow ? 0 : 1).accessibilityHidden(isLow)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 40)
            }
            .scrollDisabled(isLow)
            .onGeometryChange(for: Bool.self) { $0.size.height < 220 } action: { isLow = $0 }
        }
    }

    /// With a timetable, waiting for the next bus takes time too.
    private func left(_ guide: Guide) -> TimeInterval {
        guard !model.isPreview, let arrive = guide.trip.arrive else { return guide.progress.secondsLeft }
        return max(0, arrive.timeIntervalSinceNow)
    }

    private func arrival(_ guide: Guide) -> Date { guide.trip.arrive ?? Date().addingTimeInterval(guide.progress.secondsLeft) }

    private func bar(_ guide: Guide) -> some View {
        GeometryReader { g in
            Capsule().fill(Theme.line).overlay(alignment: .leading) {
                Capsule().fill(Theme.accent).frame(width: max(7, g.size.width * guide.progress.at / max(1, guide.trip.meters)))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }

    /// Waits until the person goes on, by the button or by leaving along the route.
    @ViewBuilder private func atStop(_ number: Int, _ guide: Guide) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(guide.next?.text ?? "").font(.title3.bold()).lineLimit(2)
                Text("\(model.settings.units.distance(guide.progress.left)) to go after this stop").font(.subheadline).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Button("End") { model.endGuiding() }.buttonStyle(BoxButton(isWide: false))
            Button("Go on") { model.goOn() }.buttonStyle(BoxButton(fill: Theme.accent, ink: .white, isWide: false))
        }
        StepList(trip: guide.trip, current: guide.progress.step).opacity(isLow ? 0 : 1).accessibilityHidden(isLow)
    }

    /// How the trail goes on: up or down, and what is still to come.
    @ViewBuilder private func along(_ guide: Guide) -> some View {
        if let heights = guide.trip.heights, heights.count > 1 {
            HeightProfile(heights: heights, meters: guide.trip.meters, color: Theme.accent, at: guide.progress.at).padding(.top, 6)
        }
        VStack(spacing: 0) {
            ForEach(model.alongTrail.filter { $0.at > guide.progress.at }.prefix(20), id: \.place.id) { next in
                Line()
                HStack(spacing: 12) {
                    KindIcon(kind: next.place.kind)
                    Text(next.place.title).font(.subheadline.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    Text("in " + model.settings.units.distance(next.at - guide.progress.at)).font(.subheadline).foregroundStyle(Theme.muted)
                }
                .frame(minHeight: 48)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var arrived: some View {
        let isTrail = model.guide?.trip.isTrail == true, place = isTrail ? nil : model.destination
        return HStack {
            Text(isTrail ? "The end of the trail" : place.map(model.title) ?? "").font(.title3.bold()).lineLimit(2)
            Spacer()
            if let place, place.isOnOpenStreetMap, place.kind.group != "place" { Button("Review") { model.goHome(); model.open(place); model.review(place) }.buttonStyle(BoxButton(isWide: false)) }
            Button("Done") { if isTrail { model.endGuiding() } else { model.goHome() } }.buttonStyle(BoxButton(fill: Theme.ink, ink: .white, isWide: false))
        }
    }
}

/// What to do next, at the top of the map.
struct Banner: View {
    @Environment(AppModel.self) private var model
    let guide: Guide

    var body: some View {
        let p = guide.progress, isCar = guide.trip.mode == .car
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.system(size: isCar ? 40 : 30, weight: .semibold)).frame(width: isCar ? 58 : 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(isCar ? .largeTitle.bold() : .title.bold()).lineLimit(1).minimumScaleFactor(0.6)
                    Text(text).font(isCar ? .title3 : .body).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if !p.hasArrived, !p.isOff, p.stop == nil { more }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Theme.ink, in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }

    private var isRiding: Bool { guide.current?.line != nil }

    private var symbol: String {
        if guide.progress.hasArrived { return "flag.fill" }
        if guide.progress.isOff { return guide.trip.isTrail ? "arrow.uturn.backward" : "arrow.triangle.2.circlepath" }
        if guide.trip.isTrail { return model.nextOnTrail?.place.kind.symbol ?? (guide.trip.mode == .bike ? "bicycle" : "figure.hiking") }
        if isRiding { return guide.current?.sign.symbol ?? "bus.fill" }
        return guide.next?.sign.symbol ?? "arrow.up"
    }

    private var title: String {
        let p = guide.progress
        if p.hasArrived { return "You have arrived" }
        if let stop = p.stop { return "You’re at stop \(stop)" }
        if p.isOff { return guide.trip.isTrail ? "Off the trail" : guide.trip.mode == .transit ? "Off the route" : "New route" }
        if guide.trip.isTrail { return model.settings.units.distance(model.nextOnTrail?.meters ?? p.left) }
        if isRiding, let n = p.stopsLeft { return n == 1 ? "1 stop" : "\(n) stops" }
        return model.settings.units.distance(p.toNext)
    }

    private var text: String {
        let p = guide.progress
        if p.hasArrived { return guide.trip.steps.last.map { String($0.text.dropFirst("Arrive at ".count)) } ?? "" }
        if p.isOff, guide.trip.isTrail {
            guard let back = p.back, let c = model.location.coordinate else { return "Go back to the line on the map" }
            return "It’s \(model.settings.units.distance(c.distance(to: back))) to the \(c.compass(to: back))"
        }
        if guide.trip.isTrail { return model.nextOnTrail.map { "to " + ($0.place.name.isEmpty ? "the " + $0.place.kind.label.lowercased() : $0.place.name) } ?? "to the end of the trail" }
        if p.isOff { return guide.trip.mode == .transit ? "Go back to the line on the map" : "Looking for another way" }
        if isRiding { return "Get off at " + (guide.current?.stops.last?.name ?? "") }
        if case .stop(let n) = guide.next?.sign { return (p.stop == nil ? "Stop \(n): " : "") + (guide.next?.text ?? "") }
        if let line = guide.next?.line, let first = guide.next?.stops.first { return "Take the \(line.ref.isEmpty ? line.name : line.ref) at \(Units.time(first.time, in: model.zone)) from \(first.name)" }
        return guide.next?.text ?? ""
    }

    @ViewBuilder private var more: some View {
        let p = guide.progress
        switch guide.trip.mode {
        case .car:
            if let lanes = guide.next?.lanes, !lanes.isEmpty, p.toNext < 250 {
                divider
                HStack(spacing: 6) {
                    ForEach(Array(lanes.enumerated()), id: \.offset) { _, lane in
                        HStack(spacing: 0) { ForEach(lane.arrows, id: \.self) { Image(systemName: $0.symbol) } }
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(lane.isGood ? Theme.ink : Color(hex: "8FA0AD"))
                            .frame(minWidth: 38, minHeight: 34)
                            .background(lane.isGood ? .white : .clear, in: .rect(cornerRadius: 7))
                            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Color(hex: "8FA0AD").opacity(lane.isGood ? 0 : 0.5)) }
                    }
                }
                .accessibilityLabel("Lanes")
            } else if let then = guide.afterNext, let next = guide.next, next.meters < 400 {
                divider
                HStack(spacing: 8) {
                    Text("Then")
                    Image(systemName: then.sign.symbol).fontWeight(.semibold)
                    Text(then.text).lineLimit(1)
                }
                .font(.subheadline)
            }
        case .bike:
            if let way = p.way {
                divider
                HStack(spacing: 8) {
                    Capsule().fill(Color(hex: Theme.wayHex(way))).strokeBorder(.white, lineWidth: 1.5).frame(width: 22, height: 10)
                    Text("\(way.label) for \(model.settings.units.distance(p.wayLeft))" + (p.nextWay.map { ", then " + $0.label.lowercased() } ?? "")).lineLimit(1).minimumScaleFactor(0.8)
                }
                .font(.subheadline)
            }
        case .walk, .transit: EmptyView()
        }
    }

    private var divider: some View { Rectangle().fill(.white.opacity(0.18)).frame(height: 1) }
}

/// The speed limit and how fast the car goes.
struct SpeedSign: View {
    @Environment(AppModel.self) private var model
    let guide: Guide

    var body: some View {
        let kmh = model.speed * 3.6, units = model.settings.units, limit = guide.progress.limit
        HStack(spacing: 8) {
            if let limit {
                Text(units.speed(kmh: Double(limit)))
                    .font(.title3.bold())
                    .frame(width: 50, height: 50)
                    .background(.white, in: .circle)
                    .overlay { Circle().strokeBorder(Color(hex: "C8102E"), lineWidth: 5) }
                    .accessibilityLabel("Limit \(units.speed(kmh: Double(limit)))")
            }
            VStack(spacing: -2) {
                Text(units.speed(kmh: kmh)).font(.title2.bold()).monospacedDigit().foregroundStyle(limit.map { kmh > Double($0) + 5 } == true ? Theme.red : Theme.ink)
                Text(units.speedName).font(.caption2).foregroundStyle(Theme.muted)
            }
            .frame(minWidth: 40)
        }
        .padding(5)
        .padding(.trailing, 8)
        .background(.white, in: .capsule)
        .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
    }
}
