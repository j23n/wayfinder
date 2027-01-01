import SwiftUI
import WayfinderKit

/// A line of public transport: how often it runs, and its stops on the way to one of its ends.
struct LineView: View {
    @Environment(AppModel.self) private var model
    let line: TransitLine
    let way: Int
    @State private var service: Timetable.Service?

    private var color: Color { Color(hex: Theme.lineHex(line.line)) }
    private var stops: [TransitLine.Stop] { line.ways.indices.contains(way) ? line.ways[way].stops : [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let service { times(service).padding(.bottom, 14) }
                direction
                ForEach(Array(stops.enumerated()), id: \.offset) { i, stop in
                    Button { model.open(stop) } label: { row(stop, isFirst: i == 0, isLast: i == stops.count - 1) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
        .task(id: way) {
            service = nil
            guard let c = stops.first?.coordinate, let timetable = (line.map.flatMap { model.library.pack($0) } ?? model.library.pack(at: c))?.timetable else { return }
            let line = line, way = way, zone = model.zone
            let found = await Task.detached { timetable.service(of: line, way: way, at: Date(), in: zone) }.value
            if !Task.isCancelled { service = found }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            LineBadge(line: line.line, isLarge: true).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(line.title).font(.title3.bold()).lineLimit(2).accessibilityAddTraits(.isHeader)
                if let network = line.network, !network.isEmpty { Text(network).font(.subheadline).foregroundStyle(Theme.muted).lineLimit(1) }
            }
            Spacer(minLength: 0)
            Button { model.back() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)) }
                .buttonStyle(RoundButton())
                .accessibilityLabel("Close")
        }
        .padding(.top, 18)
        .padding(.bottom, 12)
    }

    private func times(_ s: Timetable.Service) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let minutes = s.minutes { Text("Every \(minutes) min now").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.green) }
            if let from = stops.first?.name { Text("From \(from): first \(Units.clock(s.first, in: model.zone)), last \(Units.clock(s.last, in: model.zone))").font(.subheadline).foregroundStyle(Theme.muted) }
        }
    }

    /// Two ways are mostly there and back. A line with branches has more.
    @ViewBuilder private var direction: some View {
        let to = line.ways.indices.contains(way) ? line.ways[way].toward : ""
        if line.ways.count == 2 {
            Button { model.show(way: 1 - way) } label: { direction(to, symbol: "arrow.up.arrow.down") }
                .buttonStyle(.plain)
                .accessibilityHint("Shows the way to \(line.ways[1 - way].toward)")
        } else if line.ways.count > 2 {
            Menu {
                ForEach(line.ways.indices, id: \.self) { i in
                    Button { model.show(way: i) } label: { if i == way { Label(name(i), systemImage: "checkmark") } else { Text(name(i)) } }
                }
            } label: { direction(to, symbol: "chevron.up.chevron.down") }
                .foregroundStyle(Theme.ink)
        } else if !to.isEmpty {
            Text("To \(to)").font(.headline).padding(.bottom, 8)
        }
    }

    private func name(_ i: Int) -> String { "\(line.ways[i].stops.first?.name ?? "") – \(line.ways[i].toward)" }

    private func direction(_ to: String, symbol: String) -> some View {
        HStack {
            Text("To \(to)").font(.headline).lineLimit(1)
            Spacer(minLength: 8)
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 46)
        .background(Theme.soft, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
        .padding(.bottom, 10)
    }

    private func row(_ stop: TransitLine.Stop, isFirst: Bool, isLast: Bool) -> some View {
        HStack(spacing: 14) {
            ZStack {
                VStack(spacing: 0) {
                    Rectangle().fill(isFirst ? .clear : color)
                    Rectangle().fill(isLast ? .clear : color)
                }
                .frame(width: 5)
                Circle().fill(.white).strokeBorder(Theme.ink, lineWidth: 2.5).frame(width: 14, height: 14)
            }
            .frame(width: 16)
            Text(stop.name).font(.subheadline.weight(isFirst || isLast ? .semibold : .regular)).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            if !stop.changes.isEmpty {
                // As many signs as there is room for next to the name
                ViewThatFits(in: .horizontal) { ForEach((0 ... min(4, stop.changes.count)).reversed(), id: \.self) { signs($0, of: stop.changes) } }
            }
        }
        .frame(height: 42)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func signs(_ count: Int, of lines: [Journey.Line]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(lines.prefix(count).enumerated()), id: \.offset) { LineBadge(line: $1) }
            if lines.count > count { Text("+\(lines.count - count)").font(.footnote).foregroundStyle(Theme.muted) }
        }
        .fixedSize()
    }
}

/// The lines under the person's finger, when several share their tracks or a street.
struct LinesHereView: View {
    @Environment(AppModel.self) private var model
    let lines: [TransitLine]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PanelHeader(title: "Lines here", closes: true) { model.back() }
                ForEach(lines) { line in
                    Line()
                    Button { model.open(line) } label: {
                        HStack(spacing: 12) {
                            LineBadge(line: line.line)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(line.title).font(.subheadline.weight(.semibold))
                                if let way = line.ways.first { Text("\(way.stops.first?.name ?? "") – \(way.to)").font(.footnote).foregroundStyle(Theme.muted).lineLimit(1) }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.muted).accessibilityHidden(true)
                        }
                        .frame(minHeight: 56)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 30)
        }
    }
}
