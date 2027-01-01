import SwiftUI
import WayfinderKit

struct PlaceView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let place: Place
    @State private var showsWeek = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let from = model.cameFrom {
                    Button { model.back() } label: { Label(from.title, systemImage: "chevron.left").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.transit).frame(minHeight: 36).contentShape(.rect) }
                        .buttonStyle(.plain).padding(.top, 14).padding(.bottom, -14).accessibilityLabel("Back to \(from.title)")
                }
                header
                buttons.padding(.bottom, 14)
                if let new = model.community.addition(of: place) { addition(new) }
                if !hasMap { MapOffer(at: place.coordinate).padding(.bottom, 14) }
                // At a stop, what leaves next matters more than its history
                if ["station", "bus_stop", "ferry_stop"].contains(place.kindID) { Departures(place: place).padding(.bottom, 14) }
                About(place: place).padding(.bottom, 6)
                facts
                if place.isOnOpenStreetMap { ReviewList(place: place) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 40)
        }
    }

    private var hasMap: Bool { model.hasMap(at: place.coordinate) }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title(of: place)).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text([model.store.saved.places[place.id]?.isRenamed == true ? place.title : "", place.name.isEmpty || place.kindID == "point" ? "" : place.kindLabel, place.address].filter { !$0.isEmpty }.joined(separator: ", ")).font(.subheadline).foregroundStyle(Theme.muted)
                if let hours = place.openingHours {
                    Text(hours.summary(at: Date(), in: model.zone)).font(.subheadline.weight(.semibold)).foregroundStyle(hours.isOpen(at: Date(), in: model.zone) ? Theme.green : Theme.red)
                }
            }
            Spacer(minLength: 0)
            Menu {
                if hasMap { Button("Directions from here", systemImage: "mappin.and.ellipse") { model.directions(from: place) } }
                ShareLink(item: URL(string: "https://www.openstreetmap.org/?mlat=\(place.coordinate.lat)&mlon=\(place.coordinate.lon)#map=18/\(place.coordinate.lat)/\(place.coordinate.lon)") ?? .documentsDirectory)
            } label: { Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)) }
                .buttonStyle(RoundButton())
                .accessibilityLabel("More")
            Button { model.back() } label: { Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)) }
                .buttonStyle(RoundButton())
                .accessibilityLabel("Close")
        }
        .padding(.top, 20)
        .padding(.bottom, 14)
    }

    private var buttons: some View {
        let list = model.store.saved.list(of: place.id)
        return HStack(spacing: 8) {
            if hasMap { Button { model.directions(to: place) } label: { Label("Directions", systemImage: "arrow.triangle.turn.up.right.diamond.fill") }.buttonStyle(BoxButton.main).frame(minWidth: 132) }
            Button { model.toggleSaved(place) } label: {
                Label { Text(list == nil ? "Save" : "Saved") } icon: { Image(systemName: list == nil ? "bookmark" : "bookmark.fill").foregroundStyle(list.map { Theme.pin($0.pin) } ?? Theme.ink) }
            }
            .buttonStyle(BoxButton())
            .accessibilityValue(list?.name ?? "")
            if place.isOnOpenStreetMap, place.kind.group != "place" { Button { model.review(place) } label: { Label("Review", systemImage: "square.and.pencil") }.buttonStyle(BoxButton()) }
        }
    }

    /// Where a place is that the person added.
    private func addition(_ new: NewPlace) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Line().padding(.bottom, 12)
            Text(new.isSent ? "You added this place" : "Waiting to send").fontWeight(.semibold)
            Text(new.isSent ? "Others see it when their map gets its next update." : model.community.mapper == nil ? "It goes to OpenStreetMap once you sign in there again, in the settings." : "It goes to OpenStreetMap as soon as you’re online.").foregroundStyle(Theme.muted)
            if !new.isSent { Button("Don’t add it") { model.withdraw(new) }.buttonStyle(.plain).fontWeight(.medium).foregroundStyle(Theme.red).frame(minHeight: 44) }
        }
        .font(.subheadline)
        .padding(.bottom, new.isSent ? 12 : 0)
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let hours = place.openingHours {
                Line()
                Button { withAnimation(.snappy) { showsWeek.toggle() } } label: {
                    HStack {
                        Text("Hours").foregroundStyle(Theme.muted)
                        Spacer()
                        Image(systemName: "chevron.down").font(.footnote.bold()).foregroundStyle(Theme.muted).rotationEffect(.degrees(showsWeek ? 180 : 0))
                    }
                    .frame(minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityHint(showsWeek ? "Hides the week" : "Shows the week")
                if showsWeek {
                    ForEach(hours.week(of: Date(), in: model.zone), id: \.day) { day, text in
                        HStack(alignment: .firstTextBaseline) { Text(day); Spacer(); Text(text).multilineTextAlignment(.trailing) }.font(.subheadline).padding(.bottom, 8)
                    }
                }
            } else if !place.hours.isEmpty { fact("Hours", place.hours.replacingOccurrences(of: "\"", with: "")) }
            ForEach(place.facts, id: \.label) { fact($0.label, $0.value) }
            if !place.phone.isEmpty, let url = URL(string: "tel:" + place.phone.filter { $0.isNumber || $0 == "+" }) { link("Phone", place.phone, url) }
            if let url = website { link("Website", url.host()?.replacingOccurrences(of: "www.", with: "") ?? "", url) }
            if place.kindID == "point", model.canAdd(at: place.coordinate), model.community.addition(of: place) == nil {
                Line()
                Button { model.addPlace(at: place.coordinate) } label: { Label("Add a missing place here", systemImage: "mappin.and.ellipse").fontWeight(.medium).foregroundStyle(Theme.transit).frame(minHeight: 44).contentShape(.rect) }.buttonStyle(.plain)
            }
            if Community.canFix, place.isOnOpenStreetMap, place.kind.group != "place" {
                Line()
                Button { model.edit(place) } label: { Label("Fix information", systemImage: "pencil").fontWeight(.medium).foregroundStyle(Theme.transit).frame(minHeight: 44).contentShape(.rect) }.buttonStyle(.plain)
            }
        }
        .font(.subheadline)
    }

    private var website: URL? {
        guard !place.website.isEmpty else { return nil }
        let url = URL(string: place.website.contains("://") ? place.website : "https://" + place.website)
        return url?.host() == nil ? nil : url
    }

    @ViewBuilder private func fact(_ label: String, _ value: String) -> some View {
        Line()
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func link(_ label: String, _ value: String, _ url: URL) -> some View {
        Line()
        HStack(spacing: 16) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer(minLength: 0)
            Button(value) { openURL(url) }.buttonStyle(.plain).fontWeight(.medium).foregroundStyle(Theme.transit).lineLimit(1)
        }
        .frame(minHeight: 44)
    }
}

/// Offers the map of a place, a trail or an area without one.
struct MapOffer: View {
    @Environment(AppModel.self) private var model
    let at: Coordinate
    var button = BoxButton()

    var body: some View {
        let downloads = model.downloads
        VStack(alignment: .leading, spacing: 10) {
            if let map = downloads.map(at: at) {
                Text(map.info.title).font(.headline).foregroundStyle(Theme.ink)
                DownloadRow(map: map, label: "Download map").buttonStyle(button)
            } else if downloads.maps != nil {
                Text("No map of this area yet").foregroundStyle(Theme.muted)
            } else if downloads.couldNotLoad, !downloads.isLoading {
                Text("The list of maps couldn’t be loaded.").foregroundStyle(Theme.red)
                Button("Try again") { Task { await downloads.load() } }.buttonStyle(button)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 46)
            }
        }
        .font(.subheadline)
        .task { await downloads.loadIfNeeded() }
    }
}

/// The lines at a stop, and what leaves next.
private struct Departures: View {
    @Environment(AppModel.self) private var model
    let place: Place
    @State private var lines: [TransitLine] = []
    @State private var next: [Timetable.Next] = []
    @State private var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !lines.isEmpty {
                SectionTitle("Lines")
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(lines) { line in
                            Button { model.open(sign: line, from: place.coordinate) } label: { LineBadge(line: line.line).frame(minHeight: 44).contentShape(.rect) }
                                .buttonStyle(.plain)
                                .accessibilityLabel(line.title)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .scrollIndicators(.hidden)
                .padding(.horizontal, -20)
                .padding(.vertical, -6)
            }
            if !next.isEmpty {
                SectionTitle("Next departures")
                ForEach(next, id: \.self) { n in
                    Line()
                    Button { model.open(n, from: place.coordinate) } label: { row(n) }.buttonStyle(.plain)
                }
                if let time = next.flatMap(\.times).max(), let last = model.endedTimetable(at: [place], before: time) { OldTimetable(last: last).padding(.top, 8) }
            }
        }
        // Again when a new timetable arrives, whose lines have other numbers
        .task(id: [AnyHashable(place.id), AnyHashable(model.library.pack(at: place.coordinate)?.timetable.map(ObjectIdentifier.init))]) {
            let c = place.coordinate, railways = model.railways, id = place.id, isStation = place.kindID == "station", isFerry = place.kindID == "ferry_stop", name = place.name
            let timetable = model.library.pack(at: c)?.timetable
            let rails = await Task.detached { railways.lines(at: c, place: id, within: isStation ? 150 : 30, boats: isFerry) }.value
            lines = rails
            let others = await model.buses(at: place)
            guard !Task.isCancelled else { return }
            // A large ferry stop has several piers, and the timetable knows which boats leave from this one
            lines = !isFerry || others.isEmpty ? rails + others : others.map { line in
                var line = line
                line.line.color = rails.first { $0.line.ref.caseInsensitiveCompare(line.line.ref) == .orderedSame }?.line.color ?? line.line.color
                return line
            }
            guard let timetable else { return }
            let reach = isFerry ? await Task.detached { timetable.reach(ofFerryStop: c, named: name) }.value : isStation ? 200 : 40
            // What has left goes away, also while the page stays open
            repeat {
                let time = Date()
                next = await Task.detached { timetable.nextByLine(near: c, within: reach, after: time, limit: 16, railways: rails) }.value
                now = time
                try? await Task.sleep(for: .seconds(20))
            } while !Task.isCancelled && !next.isEmpty
        }
    }

    private func row(_ n: Timetable.Next) -> some View {
        HStack(spacing: 10) {
            LineBadge(line: n.line)
            VStack(alignment: .leading, spacing: 1) {
                Text(n.headsign).font(.subheadline).lineLimit(1)
                if n.line.isOnRequest { Text("Book ahead").font(.footnote).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 1) {
                if let first = n.times.first { Text(wait(first)).font(.subheadline.weight(.semibold)) }
                if n.times.count > 1 { Text("then " + n.times.dropFirst().map(later).joined(separator: ", ")).font(.footnote).foregroundStyle(Theme.muted) }
            }
            .monospacedDigit()
            .lineLimit(1)
            .layoutPriority(1)
        }
        .padding(.vertical, 6)
        .frame(minHeight: 46)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func minutes(_ time: Date) -> Int { Int((time.timeIntervalSince(now) / 60).rounded(.down)) }

    private func wait(_ time: Date) -> String {
        let m = minutes(time)
        return m < 1 ? "Now" : m < 60 ? "\(m) min" : Units.time(time, in: model.zone, now: now).capitalizedFirst
    }

    private func later(_ time: Date) -> String {
        let m = minutes(time)
        return m < 60 ? "\(m)" : Units.clock(time, in: model.zone)
    }
}

/// Says that times are those of the last week of a timetable that has ended.
struct OldTimetable: View {
    /// Its last day, such as "2027-03-02".
    let last: String

    var body: some View {
        if let day = try? Date(last, strategy: .iso8601.year().month().day()) {
            Text("Some timetables ended in \(day.formatted(.dateTime.month(.wide).year())). Their times are those of their last weeks.").font(.footnote).foregroundStyle(Theme.muted)
        }
    }
}
